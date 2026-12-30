#if WHYTAP_OWNER_TINYASR && arch(arm64)
import CTinyASR
import Foundation

/// One loaded set of models, with a fresh full-context pass for each preview
/// and final. The C objects stay on this actor, with no suspension mid-pass.
actor TinyASRDecoder: OnDeviceSpeechDecoding {
    static let shared = TinyASRDecoder()
    private var runtime: Runtime?

    private enum Failure: Error {
        case languageDetection
        case invalidResult
    }

    func modelIsLoaded() async -> Bool { runtime != nil }

    func prepareModel() async {
        // A failed preload is retried by decode, where its error reaches Retry.
        _ = try? load()
    }

    private func load() throws -> Runtime {
        if let runtime { return runtime }
        do {
            let loaded = try Runtime(directory: TinyASRSupport.verifiedDirectory())
            runtime = loaded
            return loaded
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Never propagate a file path or a native diagnostic to session logs.
            throw OnDeviceSpeechError.modelLoadFailed
        }
    }

    func decode(samples: [Float], language: String?) async throws -> String {
        try recognize(samples: samples, language: language, terms: [])
    }

    private func recognize(samples: [Float], language: String?, terms: [String]) throws -> String {
        try Task.checkCancellation()
        let requested = try TinyASRSupport.languageCode(language)
        guard !samples.isEmpty else { return "" }
        let loaded = try load()
        try Task.checkCancellation()
        let text: String
        if let code = try requested ?? loaded.detectLanguage(samples) {
            text = try loaded.transcribe(samples, language: code, terms: terms)
        } else {
            text = ""
        }
        try Task.checkCancellation()
        return text
    }

    /// Only an empty whole take needs Retry. An empty preview or a meeting
    /// phrase (a cough, for example) must not end the rest of the stream.
    func decodeFinal(samples: [Float], language: String?, terms: [String]) async throws -> String {
        let text = try recognize(samples: samples, language: language, terms: terms)
        return try Self.checkedResult(text, samples: samples)
    }

    /// TinyASR can pair adjacent title words into names. A standalone
    /// separator resets that pairing between unrelated dictionary entries.
    /// WHY: docs/decisions/2026-12-30-tinyasr-drop.md
    static func vocabularyContext(_ terms: [String]) -> String {
        var seen = Set<String>()
        return terms.prefix(VocabularyCache.maxTermCount).compactMap { raw -> String? in
            let term = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard !term.utf8.contains(0), term.count <= VocabularyCache.maxTermLength,
                  term.filter({ !$0.isWhitespace }).count >= 3,
                  seen.insert(term.lowercased()).inserted else { return nil }
            return term
        }.joined(separator: " | ")
    }

    /// TinyASR can miss short speech even when warm. Apply the same 100 ms
    /// RMS check as the cold-model path so a missed take can be retried.
    static func checkedResult(_ text: String, samples: [Float]) throws -> String {
        guard text.isEmpty else { return text }
        let window = 1_600
        for end in stride(from: window, through: samples.count, by: window) {
            let power = samples[(end - window)..<end].reduce(Float.zero) { $0 + $1 * $1 }
            if power / Float(window) > 0.02 * 0.02 { throw OnDeviceSpeechError.modelNoText }
        }
        return ""
    }

    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    static func append(_ data: Data, to text: inout String) throws {
        guard let words = try? JSONDecoder().decode([Word].self, from: data) else {
            throw Failure.invalidResult
        }
        for word in words where !word.text.isEmpty {
            if !text.isEmpty, word.join != true, !text.hasSuffix("\n") { text.append(" ") }
            text.append(word.text)
        }
    }

    private final class Runtime {
        let model: OpaquePointer
        let lid: OpaquePointer

        init(directory: URL) throws {
            let vadURL = directory.appendingPathComponent("silero_vad.onnx")
            let asr = directory.appendingPathComponent("en-ru-uk.tzf")
            let para = directory.appendingPathComponent("tinypar.tpar")
            let lidBytes = try Data(contentsOf: directory.appendingPathComponent("tinylid.bin"))
            let vad = try Data(contentsOf: vadURL)
            guard tinyasr_version() == 10,
                  let model = tinyasr_load_file(asr.path, vadURL.path, nil, 0) else {
                throw OnDeviceSpeechError.modelLoadFailed
            }
            guard tinyasr_set_para_file(model, para.path, nil, 0) == 1,
                  let lid = lidBytes.withUnsafeBytes({
                      tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
                  }) else {
                tinyasr_free(model)
                throw OnDeviceSpeechError.modelLoadFailed
            }
            let vadStatus = vad.withUnsafeBytes {
                tinylid_set_vad(lid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
            guard vadStatus == 0 else {
                tinylid_free(lid)
                tinyasr_free(model)
                throw OnDeviceSpeechError.modelLoadFailed
            }
            tinyasr_set_threads(model, 4)
            tinylid_set_threads(lid, 4)
            self.model = model
            self.lid = lid
        }

        deinit {
            tinylid_free(lid)
            tinyasr_free(model)
        }

        func detectLanguage(_ samples: [Float]) throws -> String? {
            var code = [CChar](repeating: 0, count: 32)
            let result = samples.withUnsafeBufferPointer {
                tinylid_detect(lid, $0.baseAddress, min($0.count, 60 * 16_000), "en,ru,uk", &code, 32, nil)
            }
            switch result {
            case 0: return nil
            case 1: return String(cString: code)
            default: throw Failure.languageDetection
            }
        }

        func transcribe(_ samples: [Float], language: String, terms: [String]) throws -> String {
            try Task.checkCancellation()
            guard let file = tinyasr_file_new(model, language, 4, nil, 0) else {
                throw OnDeviceSpeechError.modelLoadFailed
            }
            defer { tinyasr_file_free(file) }
            let context = TinyASRDecoder.vocabularyContext(terms)
            if !context.isEmpty {
                // Per-file spelling hints. A stronger bias changed unrelated words.
                // WHY: docs/decisions/2026-12-30-tinyasr-drop.md
                tinyasr_file_set_context(file, context, nil, nil, 1.5)
            }
            var text = ""
            func drain() throws {
                while true {
                    try Task.checkCancellation()
                    guard let piece = tinyasr_file_next(file) else { return }
                    // The next C call invalidates the pointer.
                    try TinyASRDecoder.append(Data(bytes: piece, count: strlen(piece)), to: &text)
                }
            }
            let chunk = 2 * 16_000
            try samples.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for offset in stride(from: 0, to: buffer.count, by: chunk) {
                    try Task.checkCancellation()
                    tinyasr_file_push(file, base.advanced(by: offset), min(chunk, buffer.count - offset))
                    try drain()
                }
            }
            tinyasr_file_finish(file)
            try drain()
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
#endif
