import Foundation
import WhytapWriting
import os

/// Each worker admits one request. A timeout releases the typing thread,
/// never the worker's slot. No backlog, callback, editor handle or saved text.
// WHY: docs/decisions/2026-12-29-type-helper-comma-window.md
private final class WritingWorker<Model>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let idle = DispatchSemaphore(value: 1)
    private let state = OSAllocatedUnfairLock(initialState: (active: false, ready: false))
    private let load: () -> Model?
    private var model: Model?
    var ready: Bool { state.withLock { $0.ready } }

    init(name: String, load: @escaping () -> Model?) {
        self.queue = DispatchQueue(label: "com.rootwise.sidekey.type-helper." + name, qos: .userInitiated)
        self.load = load
    }

    func setActive(_ active: Bool) {
        let changed = state.withLock { state in
            guard state.active != active else { return false }
            state.active = active
            if !active { state.ready = false }
            return true
        }
        guard changed else { return }
        queue.async { [weak self] in
            guard let self else { return }
            if self.state.withLock({ $0.active }) {
                if self.model == nil { self.model = self.load() }
            } else {
                self.model = nil
            }
            // A load can outlive the option that requested it.
            self.state.withLock { $0.ready = $0.active && self.model != nil }
        }
    }

    func submit<Value>(_ body: @escaping (Model) -> Value?) -> ((DispatchTime) -> Value?)? {
        guard ready, idle.wait(timeout: .now()) == .success else { return nil }
        let result = OSAllocatedUnfairLock(initialState: Value?.none)
        let work = DispatchWorkItem { [self] in
            defer { idle.signal() }
            let value = model.flatMap(body)
            result.withLock { $0 = value }
        }
        queue.async(execute: work)
        return { deadline in
            guard work.wait(timeout: deadline) == .success else { return nil }
            return result.withLock { $0 }
        }
    }
}

/// The four-word speller and the optional twelve-word punctuation scorer
/// start together. Both share one deadline. Neither can deliver an edit.
final class LocalWritingPredictor: WritingPredictor, @unchecked Sendable {
    typealias Inference = ([String], Bool, Bool, Bool) -> [String]?
    typealias Scorer = ([String]) -> (scores: [Float], clauses: Set<Int>)
    private let budget: DispatchTimeInterval
    private let local: WritingWorker<(Inference, SentencePunctuation)>
    private let context: WritingWorker<Scorer>
    var ready: Bool { local.ready }
    var contextReady: Bool { context.ready }

    convenience init() {
        self.init(loadContext: Self.installedContext, load: Self.installedModel)
    }

    init(
        budget: DispatchTimeInterval = .milliseconds(10),
        loadContext: @escaping () -> Scorer? = { nil },
        load: @escaping () -> Inference?
    ) {
        self.budget = budget
        local = WritingWorker(name: "words") { load().map { ($0, SentencePunctuation()) } }
        context = WritingWorker(name: "commas", load: loadContext)
    }

    private static func folder(_ name: String) -> URL? {
        guard HostArchitecture.isAppleSilicon,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let path = support.appendingPathComponent("Sidekey/TypeHelperModels/" + name, isDirectory: true)
        return FileManager.default.fileExists(atPath: path.path) ? path : nil
    }

    static func installedModel() -> Inference? {
        guard let directory = folder("v1") else { return nil }
        let log = Logger(subsystem: "com.rootwise.sidekey", category: "type-helper")
        do {
            let model = try LiveWritingModel(directory: directory)
            log.notice("Local writing model v1 ready")
            return model.predict
        } catch {
            log.error("Local writing model v1 unavailable, using bundled rules")
            return nil
        }
    }

    static func installedContext() -> Scorer? {
        guard folder("v1") != nil, let directory = folder("context-v1") else { return nil }
        let log = Logger(subsystem: "com.rootwise.sidekey", category: "type-helper")
        do {
            let classifier = try ContextCommaModel(directory: directory)
            log.notice("Local punctuation context v1 ready")
            return scorer(roles: classifier.wordRoles, infer: classifier.scores)
        } catch {
            log.error("Local punctuation context unavailable, using short window")
            return nil
        }
    }

    static func scorer(roles: [String: UInt16], infer: @escaping ([String]) -> [Float]?) -> Scorer {
        let clauses = ClausePunctuation(roles: roles)
        return { words in
            let terms = CommaReview.input(words)
            guard !terms.isEmpty else { return ([], []) }
            let scores = infer(terms) ?? []
            return (scores, clauses.confirmed(words, scores: scores))
        }
    }

    func setActive(_ active: Bool, punctuation: Bool = true) {
        local.setActive(active)
        context.setActive(active && punctuation)
    }

    func isCommand(_ prefix: String) -> Bool { LiveWritingModel.isCommand(prefix) }

    func predict(_ request: WritingRequest) -> WritingPrediction {
        let deadline = DispatchTime.now() + budget
        let words = request.words
        func fallback() -> WritingPrediction {
            WritingPrediction(words: request.commas ? LiveWritingModel.conjunctionsOnly(words) : nil)
        }
        guard ready else { return WritingPrediction() }
        let fast = local.submit { model, syntax in
            let proposal = model(words, request.spelling, request.revisit, request.commas)
            if request.commas {
                return syntax.evaluate(words, proposed: proposal, lead: request.lead)
            }
            return WritingPrediction(words: proposal)
        }
        guard let fast else { return fallback() }
        let score = request.context.isEmpty ? nil : context.submit { $0(request.context) }
        guard var prediction = fast(deadline) else { return fallback() }
        if let extra = score?(deadline) {
            prediction.scores = extra.scores
            prediction.clauseGaps = extra.clauses
        }
        return prediction
    }
}
