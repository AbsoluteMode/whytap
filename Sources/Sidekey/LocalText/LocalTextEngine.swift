import Foundation
import llama

// WHY: .project-docs/decisions/2026-12-15-local-text.md
// No concurrent decoding or shared conversation. Keeping weights briefly avoids
// reloading them for every sentence. All file and Metal work runs off MainActor.
actor LocalTextEngine {
    static let shared = LocalTextEngine()
    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    private let model: LocalTextModel
    private let file: URL
    private var session: Session?
    private var idle: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?

    init(model: LocalTextModel = .current, file: URL? = nil) {
        self.model = model
        self.file = file ?? model.file
    }

    func unload() {
        idle?.cancel()
        idle = nil
        session = nil
        pressure?.cancel()
        pressure = nil
    }

    private static func checkLoad() throws {
        try Task.checkCancellation()
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard level <= 1, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        else { throw LocalTextError.busy }
    }

    /// Called only for a local Smart recording. No transcript is available
    /// here. A failed warm-up leaves normal cleanup in charge of Retry.
    func prepareForSmart() {
        guard LocalTextModel.supported, !Task.isCancelled else { return }
        try? withSession { session, fresh in
            if fresh { try session.warmUp() }
        }
    }

    func complete(system: String, user: String, limit: Int = 768) throws -> String {
        try Task.checkCancellation()
        guard LocalTextModel.supported else { throw LocalTextError.failed }
        guard system.utf8.count + user.utf8.count <= 48_000 else { throw LocalTextError.tooLong }
        return try withSession { session, _ in
            try session.generate(system: system, user: user, limit: limit)
        }
    }

    private func withSession<T>(_ body: (Session, Bool) throws -> T) throws -> T {
        let fresh = session == nil
        idle?.cancel()
        do {
            try Self.checkLoad()
            if session == nil {
                try model.verify(file)
                try Self.checkLoad()
                _ = Self.backend
                session = try Session(file: file)
                let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
                source.setEventHandler { [weak self] in Task { await self?.unload() } }
                source.resume()
                pressure = source
            }
            guard let session else { throw LocalTextError.failed }
            let result = try body(session, fresh)
            let seconds = model == .compact || ProcessInfo.processInfo.isLowPowerModeEnabled ? 8 : 45
            idle = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                await self?.unloadIfIdle()
            }
            return result
        } catch {
            unload()
            throw error
        }
    }

    private func unloadIfIdle() {
        if !Task.isCancelled { unload() }
    }

    private final class Session {
        let weights: OpaquePointer
        let context: OpaquePointer
        let vocab: OpaquePointer

        init(file: URL) throws {
            var params = llama_model_default_params()
            params.n_gpu_layers = -1
            guard let weights = llama_model_load_from_file(file.path, params) else { throw LocalTextError.failed }
            var options = llama_context_default_params()
            options.n_ctx = 4096
            options.n_batch = 512
            options.n_ubatch = 256
            options.n_threads = 3
            options.n_threads_batch = 3
            guard let vocab = llama_model_get_vocab(weights),
                  let context = llama_init_from_model(weights, options) else {
                llama_model_free(weights)
                throw LocalTextError.failed
            }
            self.weights = weights
            self.vocab = vocab
            self.context = context
        }

        deinit {
            llama_free(context)
            llama_model_free(weights)
        }

        private func tokens(_ text: String, special: Bool) throws -> [llama_token] {
            var result = [llama_token](repeating: 0, count: 4096)
            let count = llama_tokenize(vocab, text, Int32(text.utf8.count), &result, 4096, false, special)
            guard count >= 0 else { throw LocalTextError.tooLong }
            return Array(result.prefix(Int(count)))
        }

        private func decode(_ chunk: ArraySlice<llama_token>, batch: OpaquePointer, position: inout Int32) throws {
            llama_batch_ext_clear(batch)
            for token in chunk {
                let index = llama_batch_ext_add_token(batch, 0, token)
                guard index >= 0, llama_batch_ext_set_pos(batch, index, &position) else {
                    throw LocalTextError.failed
                }
                position += 1
            }
            guard llama_batch_ext_set_output_logits(batch, Int32(chunk.count - 1), true),
                  llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                throw LocalTextError.failed
            }
        }

        /// Exercise both prompt and single-token Metal kernels, without
        /// sampling, before the real request. Never retain a prompt prefix.
        func warmUp() throws {
            guard let batch = llama_batch_ext_init(context) else { throw LocalTextError.failed }
            defer {
                llama_batch_ext_free(batch)
                llama_memory_clear(llama_get_memory(context), true)
            }
            var position: Int32 = 0
            let prefix = try tokens("<|im_start|>system\n", special: true)
            try LocalTextEngine.checkLoad()
            try decode(prefix[...], batch: batch, position: &position)
            try LocalTextEngine.checkLoad()
            try decode(prefix.suffix(1), batch: batch, position: &position)
        }

        func generate(system: String, user: String, limit: Int) throws -> String {
            // qwen3.5 ChatML with thinking off. Neither user text nor interpolated
            // prompt content can inject control tokens into the template.
            var prompt = try tokens("<|im_start|>system\n", special: true)
            prompt += try tokens(system, special: false)
            prompt += try tokens("<|im_end|>\n<|im_start|>user\n", special: true)
            prompt += try tokens(user, special: false)
            prompt += try tokens("<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", special: true)
            guard prompt.count + limit <= llama_n_ctx(context) else { throw LocalTextError.tooLong }
            guard let batch = llama_batch_ext_init(context) else { throw LocalTextError.failed }
            defer {
                llama_batch_ext_free(batch)
                llama_memory_clear(llama_get_memory(context), true)
            }
            guard let sampler = llama_sampler_init_greedy() else { throw LocalTextError.failed }
            defer { llama_sampler_free(sampler) }

            var position: Int32 = 0
            for start in stride(from: 0, to: prompt.count, by: 512) {
                try LocalTextEngine.checkLoad()
                try decode(prompt[start...].prefix(512), batch: batch, position: &position)
            }
            var bytes = [UInt8]()
            var piece = [CChar](repeating: 0, count: 1024)
            for step in 0...limit {
                try Task.checkCancellation()
                if step.isMultiple(of: 8) { try LocalTextEngine.checkLoad() }
                let token = llama_sampler_sample(sampler, context, -1)
                if llama_vocab_is_eog(vocab, token) {
                    guard let text = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty, !text.contains("<think>"), !text.contains("<tool_call>") else {
                        throw LocalTextError.failed
                    }
                    return text
                }
                guard step < limit else { throw LocalTextError.tooLong }
                let count = llama_token_to_piece(vocab, token, &piece, 1024, 0, false)
                guard count > 0 else { throw LocalTextError.failed }
                bytes.append(contentsOf: piece.prefix(Int(count)).map { UInt8(bitPattern: $0) })
                try decode([token], batch: batch, position: &position)
            }
            throw LocalTextError.tooLong
        }
    }
}
