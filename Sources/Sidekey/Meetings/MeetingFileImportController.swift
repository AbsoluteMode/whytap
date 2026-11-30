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
    /// A dropped file did not become a meeting, and why.
    case refused(MeetingAudioImportError)
}

/// Audio and video files put in the drop area. Each is staged at once (decoded
/// on this Mac, its manifest written) and then becomes a meeting through the
/// recorded pipeline, one at the provider at a time, quietly; the island then
/// shows the result for a few seconds.
///
/// Staging does not wait for the files ahead: a staged file survives a quit,
/// a crash or a restart for an update (launch recovery), a file that only
/// waits in memory would not.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileImportController {
    /// How long the check mark (or the failure) stays in the island once it
    /// is on screen.
    nonisolated static let resultDuration: Duration = .seconds(5)

    private let stageFile: @MainActor (URL, MeetingFileImportMode) async -> Result<UUID, MeetingAudioImportError>
    private let processStaged: @MainActor (UUID) async -> MeetingsCoordinator.AudioImportOutcome
    private let publish: @MainActor (MeetingImportIslandStatus?) -> Void
    /// Tells the app whether dropped files are still only in memory.
    private let publishStaging: @MainActor (Bool) -> Void
    private let resultDuration: Duration

    private var toStage: [(url: URL, mode: MeetingFileImportMode)] = []
    private var toProcess: [UUID] = []
    private var outcomes: [MeetingsCoordinator.AudioImportOutcome] = []
    private var stager: Task<Void, Never>?
    private var processor: Task<Void, Never>?
    private var clearTask: Task<Void, Never>?
    private var result: MeetingImportIslandStatus?
    private var resultSeen = false
    private(set) var status: MeetingImportIslandStatus?

    init(
        stageFile: @escaping @MainActor (URL, MeetingFileImportMode) async -> Result<UUID, MeetingAudioImportError>,
        processStaged: @escaping @MainActor (UUID) async -> MeetingsCoordinator.AudioImportOutcome,
        publish: @escaping @MainActor (MeetingImportIslandStatus?) -> Void,
        publishStaging: @escaping @MainActor (Bool) -> Void = { _ in },
        resultDuration: Duration = MeetingFileImportController.resultDuration
    ) {
        self.stageFile = stageFile
        self.processStaged = processStaged
        self.publish = publish
        self.publishStaging = publishStaging
        self.resultDuration = resultDuration
    }

    /// The audio files among `urls`, in their order.
    nonisolated static func audioFiles(in urls: [URL]) -> [URL] {
        urls.filter(MeetingAudioFileImporter.isRecordingFile)
    }

    var isWorking: Bool { stager != nil || processor != nil }
    /// Files not yet staged: they exist only in this process, so the app must
    /// not restart on its own now.
    var isStaging: Bool { stager != nil }
    /// Files still to become meetings.
    var remaining: Int { toStage.count + toProcess.count + inFlight }
    private var inFlight = 0

    /// Takes a drop. Every audio file in it is queued; `false` when it held none.
    @discardableResult
    func accept(_ urls: [URL], mode: MeetingFileImportMode = .notes) -> Bool {
        let audio = Self.audioFiles(in: urls)
        guard !audio.isEmpty else {
            if !isWorking { show(result: .refused(.notAudio)) }
            refresh()
            return false
        }
        clearTask?.cancel()
        result = nil
        toStage.append(contentsOf: audio.map { (url: $0, mode: mode) })
        if stager == nil {
            stager = Task { [weak self] in await self?.stageAll() }
            publishStaging(true)
        }
        refresh()
        return true
    }

    /// The result is on screen: it stays for `resultDuration` from now. A
    /// result hidden behind a recording or the agent waits to be seen.
    func resultShown() {
        guard result != nil, !resultSeen else { return }
        resultSeen = true
        let duration = resultDuration
        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.result = nil
            self?.refresh()
        }
    }

    /// The user clicked the result: it goes at once.
    func dismissResult() {
        clearTask?.cancel()
        result = nil
        refresh()
    }

    /// Returns when every dropped file is a meeting (or refused) and the
    /// result is published.
    func waitUntilIdle() async {
        while let task = stager ?? processor { await task.value }
    }

    private func stageAll() async {
        while !toStage.isEmpty {
            let next = toStage.removeFirst()
            inFlight += 1
            let staged = await stageFile(next.url, next.mode)
            inFlight -= 1
            switch staged {
            case .success(let id):
                toProcess.append(id)
                if processor == nil {
                    processor = Task { [weak self] in await self?.processAll() }
                }
            case .failure(let reason):
                outcomes.append(.refused(reason))
            }
        }
        stager = nil
        publishStaging(false)
        finishIfIdle()
    }

    private func processAll() async {
        while !toProcess.isEmpty {
            let id = toProcess.removeFirst()
            inFlight += 1
            outcomes.append(await processStaged(id))
            inFlight -= 1
        }
        processor = nil
        finishIfIdle()
    }

    private func finishIfIdle() {
        guard !isWorking else { return }
        let finished = outcomes
        outcomes = []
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
        var refused: MeetingAudioImportError?
        for outcome in outcomes {
            switch outcome {
            case .ready(let id): ready = id
            case .failed(let id): failed = id
            case .refused(let reason): refused = refused ?? reason
            }
        }
        if let failed { return .failed(failed) }
        if let refused { return .refused(refused) }
        return ready.map(MeetingImportIslandStatus.ready)
    }

    private func show(result newResult: MeetingImportIslandStatus?) {
        clearTask?.cancel()
        result = newResult
        resultSeen = false
        refresh()
    }

    private func refresh() {
        // Nothing while files are in work: the result alone is shown.
        let next: MeetingImportIslandStatus? = isWorking ? nil : result
        guard next != status else { return }
        status = next
        publish(next)
    }
}
