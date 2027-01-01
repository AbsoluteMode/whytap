import Accelerate
import Foundation

/// vImage supports the model's IEEE half-precision format in both slices
/// of the universal app, including a process running in translation.
enum HalfPrecision {
    private static func convert<Source, Destination>(
        _ values: [Source], initial: Destination,
        using transform: (UnsafePointer<vImage_Buffer>, UnsafePointer<vImage_Buffer>, vImage_Flags) -> vImage_Error
    ) -> [Destination]? {
        guard !values.isEmpty else { return [] }
        var output = [Destination](repeating: initial, count: values.count)
        let status = values.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dest in
                let width = vImagePixelCount(values.count)
                var input = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: src.baseAddress), height: 1,
                    width: width, rowBytes: src.count)
                var result = vImage_Buffer(data: dest.baseAddress, height: 1, width: width, rowBytes: dest.count)
                return transform(&input, &result, vImage_Flags(kvImageDoNotTile))
            }
        }
        return status == kvImageNoError ? output : nil
    }

    static func decode(_ values: [UInt16]) -> [Float]? {
        convert(values, initial: Float.zero, using: vImageConvert_Planar16FtoPlanarF)
    }

    static func rounded(_ values: [Float]) -> [Float] {
        let encoded = convert(values, initial: UInt16.zero, using: vImageConvert_PlanarFtoPlanar16F)
        return encoded.flatMap(decode) ?? values
    }
}

struct TensorStore {
    private struct Block: Decodable {
        let dtype: String
        let shape: [Int]
        let data_offsets: [Int]
    }
    private var tensors: [String: [Float]] = [:]
    private(set) var embeddings: [Int8] = []
    init(_ folder: ModelFolder, _ name: String) throws {
        let data = try folder.read(name + ".safetensors")
        let h = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt64.self)) } + 8
        guard h <= data.count else { throw HelperError.damaged(name) }
        let blocks = try JSONDecoder().decode([String: Block].self, from: data[8..<h])
        for (key, block) in blocks {
            let count = block.shape.reduce(1, *)
            let p = h + block.data_offsets[0]
            let end = h + block.data_offsets[1]
            guard p >= h && p < end && end <= data.count else { throw HelperError.damaged(name) }
            switch (block.dtype, end - p) {
            case ("I8", count) where key == "encoder.words.weight":
                embeddings = [Int8](repeating: 0, count: count)
                _ = embeddings.withUnsafeMutableBytes { data.copyBytes(to: $0, from: p..<end) }
            case ("F16", count * 2):
                var values = [UInt16](repeating: 0, count: count)
                _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: p..<end) }
                guard let decoded = HalfPrecision.decode(values) else { throw HelperError.damaged(name) }
                tensors[key] = decoded
            case ("F32", count * 4):
                var values = [Float](repeating: 0, count: count)
                _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: p..<end) }
                tensors[key] = values
            default: throw HelperError.damaged(name)
            }
        }
    }
    subscript(_ name: String) -> [Float] { tensors[name]! }
}

final class Tokenizer {
    let vocabulary: RecordTable
    private var memo: [String: [Int]] = [:]
    init(_ folder: ModelFolder) throws { vocabulary = try RecordTable(folder, "pieces", width: 1) }
    func clearInput() { memo.removeAll(keepingCapacity: true) }
    private func plain(_ text: String) -> [Int] {
        if let answer = memo[text] { return answer }
        if text.isEmpty { return [] }
        if text.utf8.count > 200 { return [1] }
        let bytes = Array(text.utf8)
        var answer = [Int]()
        var i = 0
        while i < bytes.count {
            var end = bytes.count
            var id = 0
            while end > i {
                if end < bytes.count && bytes[end] & 192 == 128 {
                    end -= 1
                    continue
                }
                let token = (i == 0 ? "" : "##") + String(decoding: bytes[i..<end], as: UTF8.self)
                id = vocabulary.lookup(token)
                if id > 0 { break }
                end -= 1
            }
            if id == 0 { return [1] }
            answer.append(id)
            i = end
        }
        if memo.count > 8192 { memo.removeAll(keepingCapacity: true) }
        memo[text] = answer
        return answer
    }
    func encode(_ term: String) -> [Int] {
        if !term.contains(where: { $0 == "'" || $0 == "-" || $0 == " " }) { return plain(term) }
        var result = [Int]()
        var buf = ""
        for c in term {
            if c == "'" || c == "-" || c == " " {
                result += plain(buf)
                buf = ""
                if c != " " { result += plain(String(c)) }
            } else {
                buf.append(c)
            }
        }
        result += plain(buf)
        return result
    }
    struct Sample {
        let ids: [Int], span: Range<Int>
    }
    func samples(_ q: Query) -> [Sample] {
        let l = q.left.flatMap(encode).suffix(15)
        let r = q.right.flatMap(encode).prefix(8)
        return q.rows.map { choice in
            let c = encode(choice.word).prefix(13)
            let keep = l.suffix(30 - c.count - r.count)
            var ids = [2]
            ids += keep
            let start = ids.count
            ids += c
            ids += r
            ids.append(3)
            return Sample(ids: ids, span: start..<(start + c.count))
        }
    }
    struct Chunk {
        let start: Int, ends: [Int], ids: [Int]
    }
    func segments(_ terms: [String]) -> [Chunk] {
        if terms.count < 2 { return [] }
        let tokens = terms.map { encode($0).prefix(14) }
        var start = 0
        var chunks = [Chunk]()
        while start + 1 < terms.count {
            var ids = [2]
            var ends = [Int]()
            for row in tokens[start...] {
                if ids.count + row.count > 31 { break }
                ids += row
                ends.append(ids.count - 1)
            }
            ids.append(3)
            chunks.append(Chunk(start: start, ends: ends, ids: ids))
            start += ends.count - 1
        }
        return chunks
    }
}

private struct Dense {
    let w: [Float], bias: [Float], input: Int, output: Int
    init(_ t: TensorStore, _ pre: String) {
        w = t[pre + ".weight"]
        bias = t[pre + ".bias"]
        output = bias.count
        input = w.count / output
    }
    func callAsFunction(_ x: [Float], residual: [Float]? = nil) -> [Float] {
        let m = x.count / input
        precondition(m * input == x.count)
        var y = residual ?? [Float](repeating: 0, count: m * output)
        let k = Int32(input)
        let n = Int32(output)
        cblas_sgemm(
            CblasRowMajor, CblasNoTrans, CblasTrans, Int32(m), n, k,
            1, x, k, w, k, residual == nil ? 0 : 1, &y, n)
        y.withUnsafeMutableBufferPointer { a in
            for i in 0..<m {
                let start = a.baseAddress! + i * output
                vDSP_vadd(start, 1, bias, 1, start, 1, vDSP_Length(output))
            }
        }
        return y
    }
}

private func gelu(_ x: [Float]) -> [Float] {
    var t = [Float](repeating: 0, count: x.count)
    let n = x.count
    var v: Float = 0.7071067811865476
    vDSP_vsmul(x, 1, &v, &t, 1, vDSP_Length(n))
    for i in t.indices { t[i] = (1 + erff(t[i])) * (0.5 * x[i]) }
    return t
}

private struct LayerNorm {
    let scale: [Float], offset: [Float]
    init(_ t: TensorStore, _ name: String) {
        scale = t[name + ".weight"]
        offset = t[name + ".bias"]
    }
    func apply(_ values: inout [Float]) {
        let d = scale.count
        let n = vDSP_Length(d)
        values.withUnsafeMutableBufferPointer { p in
            for i in stride(from: 0, to: p.count, by: d) {
                let v = p.baseAddress! + i
                var mean: Float = 0
                var variance: Float = 0
                vDSP_meanv(v, 1, &mean, n)
                var shift = -mean
                vDSP_vsadd(v, 1, &shift, v, 1, n)
                vDSP_measqv(v, 1, &variance, n)
                var factor = 1 / sqrtf(variance + 1e-12)
                vDSP_vsmul(v, 1, &factor, v, 1, n)
                vDSP_vma(v, 1, scale, 1, offset, 1, v, 1, n)
            }
        }
    }
}

private func softmax(_ start: UnsafeMutablePointer<Float>, count n: Int) {
    var peak: Float = -.infinity
    var sum: Float = 0
    for i in 0..<n { peak = max(peak, start[i]) }
    for i in 0..<n {
        let v = expf(start[i] - peak)
        start[i] = v
        sum += v
    }
    let inverse = 1 / sum
    for i in 0..<n { start[i] *= inverse }
}

private struct TransformerLayer {
    let qkv: Dense, out: Dense, f1: Dense, f2: Dense
    let norm1: LayerNorm, norm2: LayerNorm
    init(_ t: TensorStore, _ index: Int) {
        let p = "encoder.layers.\(index)."
        qkv = Dense(t, p + "qkv")
        out = Dense(t, p + "o")
        f1 = Dense(t, p + "ff1")
        f2 = Dense(t, p + "ff2")
        norm1 = LayerNorm(t, p + "norm1")
        norm2 = LayerNorm(t, p + "norm2")
    }
    // Flatten variable-length samples together for the dense layers. Attention
    // only sees the tokens in its own sample, without padding.
    func apply(_ x: [Float], lengths: [Int]) -> [Float] {
        let z = qkv(x)
        var merged = [Float](repeating: 0, count: x.count)
        var tmp = [Float](repeating: 0, count: 32 * 32)
        z.withUnsafeBufferPointer { q in
            merged.withUnsafeMutableBufferPointer { h in
                tmp.withUnsafeMutableBufferPointer { p in
                    let a = p.baseAddress!
                    var off = 0
                    for len in lengths {
                        let n = Int32(len)
                        for head in 0..<12 {
                            let qry = q.baseAddress! + off * 936 + head * 26
                            let key = qry + 312
                            let value = qry + 624
                            let dst = h.baseAddress! + off * 312 + head * 26
                            cblas_sgemm(
                                CblasRowMajor, CblasNoTrans, CblasTrans, n, n, 26,
                                1 / sqrtf(26), qry, 936, key, 936, 0, a, n)
                            for i in 0..<len { softmax(a + i * len, count: len) }
                            cblas_sgemm(
                                CblasRowMajor, CblasNoTrans, CblasNoTrans, n, 26, n,
                                1, a, n, value, 936, 0, dst, 312)
                        }
                        off += len
                    }
                }
            }
        }
        var y = out(merged, residual: x)
        norm1.apply(&y)
        var h = f2(gelu(f1(y)), residual: y)
        norm2.apply(&h)
        return h
    }
}

private struct WordTable {
    let rows: [Int8], scales: [Float]
    init(_ t: TensorStore) {
        rows = t.embeddings
        scales = t["encoder.words.scale"]
    }
}

private struct Encoder {
    let words: WordTable
    let pos: [Float], segment: [Float]
    let start: LayerNorm
    let layers: [TransformerLayer]
    init(_ t: TensorStore, words: WordTable) {
        self.words = words
        pos = t["encoder.pos.weight"]
        segment = t["encoder.segment.weight"]
        start = LayerNorm(t, "encoder.start")
        layers = (0..<3).map { TransformerLayer(t, $0) }
    }
    func states(_ samples: [Tokenizer.Sample]) -> [Float] {
        let lengths = samples.map { $0.ids.count }
        var x = [Float](repeating: 0, count: lengths.reduce(0, +) * 312)
        var offset = 0
        for sample in samples {
            for (i, token) in sample.ids.enumerated() {
                let base = token * 312
                let scale = words.scales[token]
                let area = sample.span.contains(i) ? 312 : 0
                for j in 0..<312 {
                    x[offset + j] = Float(words.rows[base + j]) * scale + pos[i * 312 + j] + segment[area + j]
                }
                offset += 312
            }
        }
        start.apply(&x)
        for layer in layers { x = layer.apply(x, lengths: lengths) }
        return x
    }
}

private struct Ranker {
    let mean: [Float], deviation: [Float]
    let enc: Encoder
    let local1: Dense, local2: Dense, lang1: Dense, lang2: Dense
    let head1: Dense, head2: Dense, head3: Dense
    init(_ t: TensorStore, words: WordTable) {
        enc = Encoder(t, words: words)
        mean = t["mean"]
        deviation = t["stdev"]
        local1 = Dense(t, "local.0")
        local2 = Dense(t, "local.3")
        lang1 = Dense(t, "language.0")
        lang2 = Dense(t, "language.3")
        head1 = Dense(t, "head.0")
        head2 = Dense(t, "head.3")
        head3 = Dense(t, "head.5")
    }
    func score(_ features: [Float], samples: [Tokenizer.Sample]) -> [Float] {
        let n = samples.count
        var f = features
        for i in f.indices { f[i] = min(6, max(-6, (f[i] - mean[i % 123]) / deviation[i % 123])) }
        let local = gelu(local2(gelu(local1(f))))
        let x = enc.states(samples)
        var summary = [Float](repeating: 0, count: n * 624)
        var pos = 0
        for (i, sample) in samples.enumerated() {
            let a = i * 624
            for j in 0..<312 {
                summary[a + j] = x[pos + j]
                var sum: Float = 0
                for k in sample.span { sum += x[pos + k * 312 + j] }
                summary[a + 312 + j] = sum / Float(sample.span.count)
            }
            pos += sample.ids.count * 312
        }
        let context = lang2(gelu(lang1(summary)))
        var h = [Float](repeating: 0, count: n * 288)
        for j in 0..<96 {
            var peak: Float = -.infinity
            for i in 0..<n {
                let value = j < 64 ? local[i * 64 + j] : context[i * 32 + j - 64]
                h[i * 288 + j] = value
                peak = max(peak, value)
            }
            for i in 0..<n {
                let k = i * 288 + j
                h[k + 96] = h[k] - h[j]
                h[k + 192] = h[k] - peak
            }
        }
        var y = head3(gelu(head2(gelu(head1(h)))))
        y.withUnsafeMutableBufferPointer { softmax($0.baseAddress!, count: n) }
        return y
    }
}

struct Guess {
    let word: String
    let confidence: Float
}

// Three independently trained tasks use one shared int8 token table.
final class WordNetwork {
    let tokenizer: Tokenizer
    private let ranker: Ranker
    private let short: Encoder, hot: Dense
    private let comma: Encoder, p1: Dense, p2: Dense
    private let tags: [String]
    init(_ folder: ModelFolder) throws {
        tokenizer = try Tokenizer(folder)
        let main = try TensorStore(folder, "cross")
        let words = WordTable(main)
        ranker = Ranker(main, words: words)
        tags = try folder.decode("short_words.json")
        let s = try TensorStore(folder, "short")
        short = Encoder(s, words: words)
        hot = Dense(s, "hot")
        let t = try TensorStore(folder, "commas")
        comma = Encoder(t, words: words)
        p1 = Dense(t, "punct.0")
        p2 = Dense(t, "punct.3")
    }
    func score(_ query: Query, with db: Lexicon) -> [Float] {
        ranker.score(db.features(query), samples: tokenizer.samples(query))
    }
    func guesses(_ terms: [String], lastOnly: Bool = false) -> [Guess] {
        var result = Array(repeating: Guess(word: "", confidence: 0), count: terms.count)
        if terms.count < 2 { return result }
        let chunks = tokenizer.segments(terms)
        for part in lastOnly ? chunks.suffix(1) : chunks[...] {
            let ends = part.ends
            let x = short.states([Tokenizer.Sample(ids: part.ids, span: 0..<0)])
            let from = lastOnly ? ends.count - 1 : (part.start == 0 ? 0 : 1)
            var rows = [Float]()
            for offset in from..<ends.count {
                let base = ends[offset] * 312
                rows += x[base..<(base + 312)]
            }
            let scores = hot(rows)
            let n = tags.count
            for offset in from..<ends.count {
                let base = (offset - from) * n
                var best = 0
                for j in 1..<n where scores[base + j] > scores[base + best] { best = j }
                let maxVal = scores[base + best]
                var sum: Float = 0
                for j in 0..<n { sum += expf(scores[base + j] - maxVal) }
                result[part.start + offset] = Guess(word: tags[best], confidence: 1 / sum)
            }
        }
        return result
    }
    func commas(_ terms: [String]) -> [Float] {
        var result = [Float]()
        for part in tokenizer.segments(terms) {
            let x = comma.states([Tokenizer.Sample(ids: part.ids, span: 0..<0)])
            var pair = [Float]()
            pair.reserveCapacity((part.ends.count - 1) * 936)
            for end in part.ends.dropLast() {
                let a = end * 312
                pair += x[a..<(a + 624)]
                for j in a..<(a + 312) { pair.append(x[j] * x[j + 312]) }
            }
            let values = p2(gelu(p1(pair)))
            result += values.map { 1 / (1 + expf(-$0)) }
        }
        return result
    }
}
