import Foundation
import WhytapWriting
import os

/// The event tap can consume only an immediate result for this boundary.
/// The worker never sees the field, a keystroke, or a callback to deliver edits.
// WHY: docs/decisions/2026-12-29-local-type-helper.md
final class LocalWritingPredictor: WritingPredictor, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.rootwise.sidekey.type-helper", qos: .userInitiated)
    private let idle = DispatchSemaphore(value: 1)
    private let available = OSAllocatedUnfairLock(initialState: false)
    typealias Inference = ([String], Bool, Bool, Bool) -> [String]?
    private let load: () -> Inference?
    private let budget: DispatchTimeInterval

    // All access to the network and its temporary dictionaries is serial.
    private var model: Inference?
    var ready: Bool { available.withLock { $0 } }

    init(
        budget: DispatchTimeInterval = .milliseconds(10),
        load: @escaping () -> Inference? = LocalWritingPredictor.installedModel
    ) {
        self.budget = budget
        self.load = load
    }

    static func installedModel() -> Inference? {
        guard HostArchitecture.isAppleSilicon,
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let directory = support.appendingPathComponent("Sidekey/TypeHelperModels/v1", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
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

    func setActive(_ active: Bool) {
        if !active { available.withLock { $0 = false } }
        queue.async { [weak self] in
            guard let self else { return }
            if active {
                if self.model == nil { self.model = self.load() }
            } else {
                self.model = nil
            }
            self.available.withLock { $0 = self.model != nil }
        }
    }

    func isCommand(_ prefix: String) -> Bool { LiveWritingModel.isCommand(prefix) }

    func predict(_ words: [String], spelling: Bool, revisit: Bool, commas: Bool) -> [String]? {
        // Never queue up typed text behind loading or a slow prediction.
        guard ready else { return nil }
        func fallback() -> [String]? {
            commas ? LiveWritingModel.conjunctionsOnly(words) : nil
        }
        guard idle.wait(timeout: .now()) == .success else { return fallback() }
        let result = OSAllocatedUnfairLock(initialState: [String]?.none)
        let work = DispatchWorkItem { [self] in
            defer { idle.signal() }
            let prediction = model?(words, spelling, revisit, commas)
            result.withLock { $0 = prediction }
        }
        queue.async(execute: work)
        guard work.wait(timeout: .now() + budget) == .success else { return fallback() }
        return result.withLock { $0 }
    }
}
