import Foundation

/// What the island's right band shows for files put in the drop area: only
/// the result. While a file is transcribed the island shows nothing (the
/// owner found a spinner there distracting), and while a file is dragged the
/// area itself answers.
enum MeetingImportIslandStatus: Equatable, Sendable {
    /// The last batch is done; the id is its newest meeting.
    case ready(UUID)
    /// A meeting of the last batch failed; its row carries the reason.
    case failed(UUID)
    /// A dropped file was not usable audio; nothing was made from it.
    case refused
}

/// Audio files dropped on the island, one at a time: each becomes a meeting
/// through `MeetingsCoordinator.importAudioFile`, quietly; the island then
/// shows the result for a few seconds. A second drop while one file is
/// in work joins the queue.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileImportController {
    /// How long the check mark (or the failure) stays in the island.
    nonisolated static let resultDuration: Duration = .seconds(5)

    private let importFile: @MainActor (URL, MeetingFileImportMode) async -> MeetingsCoordinator.AudioImportOutcome
    private let publish: @MainActor (MeetingImportIslandStatus?) -> Void
    private let resultDuration: Duration

    private var queue: [(url: URL, mode: MeetingFileImportMode)] = []
    private var outcomes: [MeetingsCoordinator.AudioImportOutcome] = []
    private var worker: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?
    /// A file is at `importFile` right now (it has left `queue`).
    private var inFlight = false
    private var result: MeetingImportIslandStatus?
    private(set) var status: MeetingImportIslandStatus?

    init(
        importFile: @escaping @MainActor (URL, MeetingFileImportMode) async -> MeetingsCoordinator.AudioImportOutcome,
        publish: @escaping @MainActor (MeetingImportIslandStatus?) -> Void,
        resultDuration: Duration = MeetingFileImportController.resultDuration
    ) {
        self.importFile = importFile
        self.publish = publish
        self.resultDuration = resultDuration
    }

    /// The audio files among `urls`, in their order.
    nonisolated static func audioFiles(in urls: [URL]) -> [URL] {
        urls.filter(MeetingAudioFileImporter.isRecordingFile)
    }

    var isWorking: Bool { worker != nil }
    /// Files still to be made into meetings, the one in work included.
    var remaining: Int { queue.count + (inFlight ? 1 : 0) }

    /// Takes a drop. Every audio file in it is queued; `false` when it held none.
    @discardableResult
    func accept(_ urls: [URL], mode: MeetingFileImportMode = .notes) -> Bool {
        let audio = Self.audioFiles(in: urls)
        guard !audio.isEmpty else {
            if worker == nil { show(result: .refused) }
            refresh()
            return false
        }
        clearTask?.cancel()
        result = nil
        queue.append(contentsOf: audio.map { (url: $0, mode: mode) })
        if worker == nil {
            worker = Task { [weak self] in await self?.drain() }
        }
        refresh()
        return true
    }

    /// The user clicked the result: it goes at once.
    func dismissResult() {
        clearTask?.cancel()
        result = nil
        refresh()
    }

    /// Returns when the queue is empty and its result is shown.
    func waitUntilIdle() async {
        await worker?.value
    }

    private func drain() async {
        while !queue.isEmpty {
            let next = queue.removeFirst()
            inFlight = true
            refresh()
            outcomes.append(await importFile(next.url, next.mode))
            inFlight = false
        }
        let finished = outcomes
        outcomes = []
        worker = nil
        show(result: Self.summary(of: finished))
    }

    /// One mark for a batch. A failure outranks a refusal, which outranks
    /// success: finished meetings also announce themselves ("Meeting notes are
    /// ready"), a file that became nothing does not.
    nonisolated static func summary(
        of outcomes: [MeetingsCoordinator.AudioImportOutcome]
    ) -> MeetingImportIslandStatus? {
        var ready: UUID?
        var failed: UUID?
        var refused = false
        for outcome in outcomes {
            switch outcome {
            case .ready(let id): ready = id
            case .failed(let id): failed = id
            case .refused: refused = true
            }
        }
        if let failed { return .failed(failed) }
        if refused { return .refused }
        return ready.map(MeetingImportIslandStatus.ready)
    }

    private func show(result newResult: MeetingImportIslandStatus?) {
        clearTask?.cancel()
        result = newResult
        refresh()
        guard newResult != nil else { return }
        let duration = resultDuration
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.result = nil
            self?.refresh()
        }
    }

    private func refresh() {
        // Nothing while files are in work: the result alone is shown.
        let next: MeetingImportIslandStatus? = worker != nil ? nil : result
        guard next != status else { return }
        status = next
        publish(next)
    }
}
