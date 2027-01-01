import AppKit
import AVFoundation
import XCTest
@testable import Sidekey

/// An audio file dropped on the island becomes a meeting through the recorded
/// meeting pipeline.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingAudioFileImportTests: XCTestCase {
    private var root: URL!
    private var stagingRoot: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var store: MeetingsStore!
    private var islandStatuses: [MeetingImportIslandStatus?] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("whytap-audio-import-\(UUID().uuidString)")
        stagingRoot = root.appendingPathComponent("meetings-staging")
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        suiteName = "meeting.audio.import.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = try MeetingsStore(rootDirectory: root.appendingPathComponent("store"))
        islandStatuses = []
    }

    override func tearDown() async throws {
        await store.close()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - The user scenario, end to end

    /// Drop a file: a meeting with its notes and transcript exists, made by
    /// the real processor from the staged audio, and the staged copy is gone.
    func testDroppedFileBecomesAMeetingWithNotesAndTranscript() async throws {
        let file = root.appendingPathComponent("Weekly sync.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 44_100, channels: 2)
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        try FileManager.default.setAttributes([.creationDate: weekAgo], ofItemAtPath: file.path)
        let dropped = Date(timeIntervalSince1970: 1_780_000_000)

        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 1, text: "Let us ship on Friday."),
            TranscriptSegment(speaker: "Speaker 2", start: 1, end: 2, text: "Agreed."),
        ])
        let llm = NoteLLMClient(note: "<!-- protocol:v1 -->\n# Release plan\n\nShip on Friday.\n\n## Tasks\n- None")
        let coordinator = makeCoordinator(
            processor: makeRealProcessor(transcriber: transcriber, llm: llm), now: { dropped }
        )
        var events: [MeetingsCoordinatorEvent] = []
        let listener = Task { for await event in coordinator.events { events.append(event) } }
        defer { listener.cancel() }

        let outcome = await coordinator.importAudioFile(at: file)

        guard case .ready(let id) = outcome else { return XCTFail("expected a ready meeting, got \(outcome)") }
        let row = try await store.list().first { $0.id == id }
        XCTAssertEqual(row?.progressStatus, .ready)
        XCTAssertEqual(row?.title, "Release plan", "the notes title the meeting, as for a recorded call")
        XCTAssertEqual(row?.startedAt, dropped, "dated by the drop, so it is on top of the list; not by the week-old file")
        XCTAssertEqual(row?.durationSeconds, 2)
        let markdown = try await store.markdown(id: id)
        XCTAssertTrue(markdown?.contains("Ship on Friday.") == true)
        let transcript = try await store.transcript(id: id)
        XCTAssertEqual(transcript?.map(\.text), ["Let us ship on Friday.", "Agreed."])
        XCTAssertEqual(transcript?.first?.speaker, "Speaker 1", "the provider's speakers are kept")
        // The provider got one valid 16 kHz mono upload of the whole file.
        XCTAssertEqual(transcriber.uploads.count, 1)
        XCTAssertEqual(Double(transcriber.uploads.first ?? 0) / 32_000, 2, accuracy: 0.05)
        XCTAssertTrue(llm.prompts.first?.contains("Let us ship on Friday.") == true)
        // Nothing of the file stays staged, and the file itself is untouched.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        await waitFor { !events.isEmpty }
        guard case .newMeetingAvailable(let announced)? = events.first else {
            return XCTFail("expected the ready event, got \(events)")
        }
        XCTAssertEqual(announced, id)
    }

    /// Without a Meeting notes model the file still becomes a meeting: its
    /// transcript, ready, like a recording.
    func testDroppedFileWithoutNotesModelIsStoredWithItsTranscript() async throws {
        let file = root.appendingPathComponent("call.wav")
        try AudioFixture.write(to: file, seconds: 1)
        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: nil, start: 0, end: 1, text: "Hello team"),
        ])
        let llm = NoteLLMClient(note: "unused")
        let coordinator = makeCoordinator(
            processor: makeRealProcessor(transcriber: transcriber, llm: llm, notesModel: false)
        )

        let outcome = await coordinator.importAudioFile(at: file)

        guard case .ready(let id) = outcome else { return XCTFail("expected a ready meeting, got \(outcome)") }
        XCTAssertEqual(llm.prompts.count, 0)
        let markdown = try await store.markdown(id: id)
        XCTAssertEqual(markdown, MeetingBYOKProcessor.transcriptOnlyMarkdown)
        let transcript = try await store.transcript(id: id)
        XCTAssertEqual(transcript?.map(\.text), ["Hello team"])
    }

    // MARK: - Video

    /// A meeting saved as video (Zoom, Teams, Meet, a screen recording): the
    /// sound becomes the meeting; the picture is never staged.
    func testDroppedVideoBecomesAMeetingFromItsSound() async throws {
        let video = root.appendingPathComponent("Zoom meeting.mp4")
        try await VideoFixture.write(to: video, seconds: 2, audioTracks: 1)
        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 2, text: "Budget approved."),
        ])
        let llm = NoteLLMClient(note: "<!-- protocol:v1 -->\n# Budget review\n\nApproved.")
        let coordinator = makeCoordinator(processor: makeRealProcessor(transcriber: transcriber, llm: llm))
        let videoBytes = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int
        )

        let outcome = await coordinator.importAudioFile(at: video)

        guard case .ready(let id) = outcome else { return XCTFail("expected a ready meeting, got \(outcome)") }
        let row = try await store.list().first { $0.id == id }
        XCTAssertEqual(row?.title, "Budget review")
        let transcript = try await store.transcript(id: id)
        XCTAssertEqual(transcript?.map(\.text), ["Budget approved."])
        // What went to the provider is 16 kHz mono audio of the video's length.
        XCTAssertEqual(Double(transcriber.uploads.first ?? 0) / 32_000, 2, accuracy: 0.25)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int, videoBytes,
            "the video itself is only read"
        )
    }

    func testOnlyTheSoundOfAVideoIsStaged() async throws {
        let video = root.appendingPathComponent("screen recording.mov")
        try await VideoFixture.write(to: video, seconds: 2, audioTracks: 1)
        let dir = root.appendingPathComponent("decoded")

        let converted = try await MeetingAudioFileImporter().convert(video, into: dir)

        XCTAssertEqual(converted.durationSeconds, 2, accuracy: 0.25)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["chunk-000.wav"])
        let pcm = try MeetingPCM16WAVReader.readPCM16Data(from: converted.chunkURLs[0])
        let peak = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        XCTAssertGreaterThan(peak, 3_000, "the tone of the sound track is there")
    }

    /// Recorders that keep each side on its own track (microphone and system
    /// sound): every track is mixed into the one meeting.
    func testVideoWithSeveralSoundTracksIsMixedIntoOneMeeting() async throws {
        let video = root.appendingPathComponent("two tracks.mov")
        try await VideoFixture.write(to: video, seconds: 2, audioTracks: 2)
        let dir = root.appendingPathComponent("decoded")

        let converted = try await MeetingAudioFileImporter().convert(video, into: dir)

        XCTAssertEqual(converted.durationSeconds, 2, accuracy: 0.25, "mixed, not played one after another")
        XCTAssertEqual(converted.chunkURLs.count, 1)
    }

    func testVideoWithoutSoundIsRefusedAndNothingIsStaged() async throws {
        let video = root.appendingPathComponent("silent screen.mov")
        try await VideoFixture.write(to: video, seconds: 1, audioTracks: 0)
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)

        let outcome = await coordinator.importAudioFile(at: video)

        XCTAssertEqual(outcome, .refused(.noAudio))
        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
    }

    /// A container or codec AVFoundation does not read (a .webm, a damaged
    /// .mp4) is refused like corrupt audio.
    func testVideoThatCannotBeDecodedIsRefused() async throws {
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)
        for name in ["meeting.mp4", "meeting.webm"] {
            let file = root.appendingPathComponent(name)
            try Data(repeating: 0x5A, count: 4_096).write(to: file)
            guard MeetingAudioFileImporter.isRecordingFile(file) else { continue }

            let outcome = await coordinator.importAudioFile(at: file)

            XCTAssertEqual(outcome, .refused(.unreadable), name)
        }
        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
    }

    // MARK: - How the file reaches the pipeline

    func testFileIsStagedLikeAStoppedRecordingBeforeProcessingStarts() async throws {
        let file = root.appendingPathComponent("Interview with Ana.m4a")
        try AudioFixture.write(to: file, seconds: 2, format: .aac)
        let recorded = Date(timeIntervalSince1970: 1_770_000_000)
        let processor = ImportSpyProcessor()
        var manifestAtStart: MeetingFinalizeManifest?
        var rowAtStart: MeetingMetaWithLocalState?
        let staging: URL = stagingRoot
        let store: MeetingsStore = store
        processor.onProcess = { event in
            let dir = staging.appendingPathComponent(event.meetingId.uuidString)
            manifestAtStart = MeetingFinalizeManifestStore().scan(stagingRoot: staging)
                .first { $0.dir.lastPathComponent == dir.lastPathComponent }?.manifest
            rowAtStart = try? await store.list().first { $0.id == event.meetingId }
        }
        let coordinator = makeCoordinator(processor: processor, now: { recorded })

        let outcome = await coordinator.importAudioFile(at: file)

        let call = try XCTUnwrap(processor.calls.first)
        XCTAssertEqual(outcome, .ready(call.event.meetingId))
        XCTAssertEqual(call.event.reason, .user)
        XCTAssertNil(call.continuation)
        XCTAssertEqual(call.startedAt, recorded)
        XCTAssertEqual(call.event.totalDurationSeconds, 2, accuracy: 0.2)
        XCTAssertEqual(
            try XCTUnwrap(call.endedAt).timeIntervalSince(recorded), call.event.totalDurationSeconds, accuracy: 0.001
        )
        XCTAssertEqual(call.event.sourceTitle, "Interview with Ana")
        // Durable before the provider is asked: a quit here is recovered.
        XCTAssertEqual(manifestAtStart?.recorderMeetingId, call.event.meetingId)
        XCTAssertEqual(manifestAtStart?.sourceTitle, "Interview with Ana")
        XCTAssertEqual(manifestAtStart?.isFinal, true)
        XCTAssertEqual(manifestAtStart?.chunkFileNames, ["chunk-000.wav"])
        // The list already shows the file by its name while it is in work.
        XCTAssertEqual(rowAtStart?.progressStatus, .transcribing)
        XCTAssertEqual(rowAtStart?.title, "Interview with Ana")
    }

    // MARK: - Edge cases

    func testAFileThatIsNotAudioIsRefusedAndNothingIsStaged() async throws {
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)
        for name in ["notes.txt", "archive.zip", "report.pdf"] {
            let file = root.appendingPathComponent(name)
            try Data("not audio".utf8).write(to: file)

            let outcome = await coordinator.importAudioFile(at: file)

            XCTAssertEqual(outcome, .refused(.notAudio), name)
        }
        let folder = root.appendingPathComponent("folder.wav")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folderOutcome = await coordinator.importAudioFile(at: folder)
        XCTAssertEqual(folderOutcome, .refused(.notAudio))

        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 0)
    }

    func testCorruptAudioIsRefusedAndLeavesNoMeetingAndNoStagedAudio() async throws {
        let file = root.appendingPathComponent("broken.mp3")
        try Data(repeating: 0x5A, count: 4_096).write(to: file)
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)

        let outcome = await coordinator.importAudioFile(at: file)

        XCTAssertEqual(outcome, .refused(.unreadable))
        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 0)
    }

    func testAudioFileWithoutSamplesIsRefused() async throws {
        let file = root.appendingPathComponent("empty.wav")
        try AudioFixture.write(to: file, seconds: 0)
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)

        let outcome = await coordinator.importAudioFile(at: file)

        guard case .refused(let reason) = outcome else { return XCTFail("expected a refusal, got \(outcome)") }
        XCTAssertTrue([.noAudio, .unreadable].contains(reason), "\(reason)")
        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
    }

    /// The provider fails (an error, a timeout): the meeting is listed as
    /// failed under the file's name and its staged audio waits for the retry,
    /// exactly like a failed recording.
    func testProviderFailureLeavesAFailedMeetingAndItsStagedAudio() async throws {
        let file = root.appendingPathComponent("Board call.wav")
        try AudioFixture.write(to: file, seconds: 1)
        let processor = ImportSpyProcessor()
        processor.error = MeetingBYOKProcessingError.upstreamError("Deepgram is not responding (503).")
        let coordinator = makeCoordinator(processor: processor)

        let outcome = await coordinator.importAudioFile(at: file)

        guard case .failed(let id) = outcome else { return XCTFail("expected a failed meeting, got \(outcome)") }
        let row = try await store.list().first { $0.id == id }
        XCTAssertEqual(row?.progressStatus, .failed)
        XCTAssertEqual(row?.title, "Board call")
        XCTAssertTrue(row?.failureReason?.contains("503") == true)
        let dir = stagingRoot.appendingPathComponent(id.uuidString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("chunk-000.wav").path))
        XCTAssertTrue(MeetingFinalizeManifestStore().manifestExists(in: dir))

        // The next launch retries it from the staged audio, with its name.
        processor.error = nil
        let relaunched = makeCoordinator(processor: processor)
        await relaunched.recoverFinalizeManifestsOnLaunch()

        XCTAssertEqual(processor.calls.count, 2)
        XCTAssertEqual(processor.calls.last?.event.meetingId, id)
        XCTAssertEqual(processor.calls.last?.event.sourceTitle, "Board call")
        let recovered = try await store.list().first { $0.id == id }
        XCTAssertEqual(recovered?.progressStatus, .ready)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testWithoutAMeetingsProviderTheMeetingFailsWithTheSettingsHint() async throws {
        let file = root.appendingPathComponent("call.wav")
        try AudioFixture.write(to: file, seconds: 1)
        let processor = ImportSpyProcessor()
        processor.active = false
        let coordinator = makeCoordinator(processor: processor)

        let outcome = await coordinator.importAudioFile(at: file)

        guard case .failed(let id) = outcome else { return XCTFail("expected a failed meeting, got \(outcome)") }
        XCTAssertEqual(processor.calls.count, 0, "no provider is asked")
        let row = try await store.list().first { $0.id == id }
        XCTAssertEqual(row?.failureReason, MeetingsCoordinator.processorNotConfiguredMessage)
        XCTAssertTrue(MeetingFinalizeManifestStore().manifestExists(
            in: stagingRoot.appendingPathComponent(id.uuidString)
        ))
    }

    func testMeetingNotesSwitchedOffRefusesTheFile() async throws {
        let file = root.appendingPathComponent("call.wav")
        try AudioFixture.write(to: file, seconds: 1)
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor, enabled: false)

        let outcome = await coordinator.importAudioFile(at: file)

        XCTAssertEqual(outcome, .refused(.unavailable))
        XCTAssertEqual(processor.calls.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
    }

    /// A second file dropped while the first is at the provider is its own
    /// meeting; neither waits for nor disturbs the other.
    func testTwoFilesInWorkAtOnceBecomeTwoMeetings() async throws {
        let first = root.appendingPathComponent("first.wav")
        let second = root.appendingPathComponent("second.wav")
        try AudioFixture.write(to: first, seconds: 1)
        try AudioFixture.write(to: second, seconds: 1)
        let processor = ImportSpyProcessor()
        processor.delay = .milliseconds(150)
        let coordinator = makeCoordinator(processor: processor)

        async let one = coordinator.importAudioFile(at: first)
        async let two = coordinator.importAudioFile(at: second)
        let outcomes = await [one, two]

        guard case .ready(let a) = outcomes[0], case .ready(let b) = outcomes[1] else {
            return XCTFail("expected two ready meetings, got \(outcomes)")
        }
        XCTAssertNotEqual(a, b)
        let rows = try await store.list()
        XCTAssertEqual(Set(rows.map(\.id)), [a, b])
        XCTAssertEqual(Set(rows.compactMap(\.progressStatus.rawValue)), [MeetingProgressStatus.ready.rawValue])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path), [])
    }

    /// The retention sweep (launch, full wake) removes staged directories
    /// that have no manifest once they are quiet for an hour. A file still
    /// being decoded has no manifest yet.
    func testSweepKeepsTheDirectoryOfAFileThatIsStillBeingDecoded() async throws {
        let file = root.appendingPathComponent("long.wav")
        try AudioFixture.write(to: file, seconds: 1)
        let processor = ImportSpyProcessor()
        let coordinator = makeCoordinator(processor: processor)
        let survived = SweepProbe()

        let outcome = await coordinator.importAudioFile(at: file) { source, dir in
            let converted = try await MeetingAudioFileImporter().convert(source, into: dir)
            let old = Date().addingTimeInterval(-3 * 3_600)
            for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) + [dir] {
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            }
            await coordinator.recoverFinalizeManifestsOnLaunch()
            survived.set(FileManager.default.fileExists(atPath: dir.path))
            return converted
        }

        XCTAssertEqual(survived.value, true, "a directory still being filled is not swept")
        guard case .ready = outcome else { return XCTFail("expected a ready meeting, got \(outcome)") }
    }

    // MARK: - Decoding

    func testStereoFileIsDecodedToThePipelineFormat() async throws {
        let file = root.appendingPathComponent("stereo.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 44_100, channels: 2)
        let dir = root.appendingPathComponent("decoded")

        let converted = try await MeetingAudioFileImporter().convert(file, into: dir)

        XCTAssertEqual(converted.durationSeconds, 2, accuracy: 0.05)
        XCTAssertEqual(converted.chunkURLs.map(\.lastPathComponent), ["chunk-000.wav"])
        // The upload builder validates every chunk header: 16 kHz, mono, PCM16.
        let upload = root.appendingPathComponent("upload.wav")
        let bytes = try MeetingAudioUpload.write(chunkURLs: converted.chunkURLs, to: upload)
        XCTAssertEqual(Double(bytes) / 32_000, converted.durationSeconds, accuracy: 0.001)
        // A 440 Hz tone is not silence after the mixdown.
        let pcm = try MeetingPCM16WAVReader.readPCM16Data(from: converted.chunkURLs[0])
        let peak = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
        XCTAssertGreaterThan(peak, 3_000)
    }

    func testLongFileIsCutIntoRecorderSizedChunks() async throws {
        let file = root.appendingPathComponent("long.wav")
        try AudioFixture.write(to: file, seconds: 65, sampleRate: 8_000, channels: 1)
        let dir = root.appendingPathComponent("decoded")

        let converted = try await MeetingAudioFileImporter().convert(file, into: dir)

        XCTAssertEqual(converted.chunkURLs.map(\.lastPathComponent), ["chunk-000.wav", "chunk-001.wav", "chunk-002.wav"])
        XCTAssertEqual(converted.durationSeconds, 65, accuracy: 0.05)
        let first = try MeetingPCM16WAVReader.readPCM16Data(from: converted.chunkURLs[0])
        XCTAssertEqual(first.count, MeetingAudioFileImporter.chunkByteCount)
        let upload = root.appendingPathComponent("upload.wav")
        XCTAssertNoThrow(try MeetingAudioUpload.write(chunkURLs: converted.chunkURLs, to: upload))
    }

    func testCompressedAudioIsDecoded() async throws {
        let file = root.appendingPathComponent("voice memo.m4a")
        try AudioFixture.write(to: file, seconds: 3, format: .aac)
        let dir = root.appendingPathComponent("decoded")

        let converted = try await MeetingAudioFileImporter().convert(file, into: dir)

        XCTAssertEqual(converted.durationSeconds, 3, accuracy: 0.2)
    }

    func testOnlyAudioAndVideoTypesAreRecordings() throws {
        for name in ["a.wav", "a.m4a", "a.mp3", "a.aiff", "a.caf", "a.flac", "a.mp4", "a.mov", "a.m4v"] {
            XCTAssertTrue(MeetingAudioFileImporter.isRecordingFile(root.appendingPathComponent(name)), name)
        }
        for name in ["a.txt", "a.pdf", "a.zip", "a.png", "a"] {
            XCTAssertFalse(MeetingAudioFileImporter.isRecordingFile(root.appendingPathComponent(name)), name)
        }
        XCTAssertFalse(MeetingAudioFileImporter.isRecordingFile(URL(string: "https://example.com/a.mp3")!))
    }

    func testTitleIsTheFileNameWithoutItsExtension() {
        XCTAssertEqual(MeetingAudioFileImporter.title(of: URL(fileURLWithPath: "/tmp/Weekly sync.m4a")), "Weekly sync")
        XCTAssertNil(MeetingAudioFileImporter.title(of: URL(fileURLWithPath: "/tmp/ .wav")))
        let long = String(repeating: "a", count: 300)
        XCTAssertEqual(MeetingAudioFileImporter.title(of: URL(fileURLWithPath: "/tmp/\(long).wav"))?.count, 120)
    }

    private func makeDropPath(
        coordinator: MeetingsCoordinator, eyeClosed: @escaping () -> Bool = { false }
    ) -> (area: MeetingFileDropAreaView, controller: MeetingFileImportController, zone: MeetingFileDropZone) {
        let controller = MeetingFileImportController(
            stageFile: { await coordinator.stageAudioFile(at: $0, mode: $1) },
            processStaged: { await coordinator.processStagedAudioFile($0) },
            publish: { [weak self] in self?.islandStatuses.append($0) }
        )
        let zone = MeetingFileDropZone(
            isEnabled: { !eyeClosed() && coordinator.canImportAudioFiles },
            refusal: { await coordinator.audioFilesRefusal($0) },
            onDrop: { controller.accept($0, mode: $1) }
        )
        let area = zone.areaView
        area.reduceMotion = { true }
        area.frame = Self.dropBounds
        return (area, controller, zone)
    }

    /// The whole drop path from the drag destination's own entry points, as
    /// AppKit calls them: the file enters the Note box, the drop is offered
    /// and performed, and a meeting with notes exists. Build 1855 passed every
    /// test below this layer while no drop ever reached it.
    func testAFileInTheNoteBoxGoesFromTheDragDestinationToAMeetingWithNotes() async throws {
        let file = root.appendingPathComponent("Board call.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 44_100, channels: 2)
        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 2, text: "Budget approved."),
        ])
        let llm = NoteLLMClient(note: "<!-- protocol:v1 -->\n# Board call\n\nBudget approved.\n\n## Tasks\n- None")
        let coordinator = makeCoordinator(processor: makeRealProcessor(transcriber: transcriber, llm: llm))
        let path = makeDropPath(coordinator: coordinator)
        let area = path.area
        let drag = FakeDrag(files: [file], at: NSPoint(x: area.bounds.maxX - 60, y: 40))

        XCTAssertEqual(area.draggingEntered(drag), .copy)
        XCTAssertEqual(area.phase, .targeted(.notes))
        XCTAssertEqual(area.draggingUpdated(drag), .copy)
        XCTAssertTrue(area.prepareForDragOperation(drag))
        XCTAssertTrue(area.performDragOperation(drag))
        XCTAssertTrue(area.isSettled, "the area stays while the file is looked at")
        await path.zone.waitForAnswer()
        XCTAssertEqual(area.phase, .accepted(.notes), "the check mark answers the drop in its box")
        area.draggingEnded(drag)
        XCTAssertEqual(area.phase, .accepted(.notes), "the end of the drag does not take the answer away")

        await path.controller.waitUntilIdle()
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.progressStatus, .ready)
        XCTAssertEqual(rows.first?.title, "Board call")
        let id = try XCTUnwrap(rows.first?.id)
        let markdown = try await store.markdown(id: id)
        XCTAssertEqual(markdown?.contains("Budget approved."), true)
        XCTAssertEqual(islandStatuses, [.ready(id)], "the island was quiet until the check mark")
        XCTAssertEqual(llm.prompts.count, 1)
    }

    /// The Transcribe box: the audio goes to the Meetings provider, nothing
    /// goes to the Meeting notes model although one is configured, and the
    /// meeting is ready with its transcript under the file's name. Make
    /// notes then writes the notes from that transcript.
    func testAFileInTheTranscribeBoxIsStoredWithItsTranscriptAndAsksNoNotesModel() async throws {
        let file = root.appendingPathComponent("Client interview.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 16_000, channels: 1)
        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 2, text: "We need invoices by Monday."),
        ])
        let llm = NoteLLMClient(note: "<!-- protocol:v1 -->\n# Invoices\n\nBy Monday.\n\n## Tasks\n- None")
        let coordinator = makeCoordinator(processor: makeRealProcessor(transcriber: transcriber, llm: llm))
        let path = makeDropPath(coordinator: coordinator)
        let area = path.area
        let drag = FakeDrag(files: [file], at: NSPoint(x: 60, y: 40))

        XCTAssertEqual(area.draggingEntered(drag), .copy)
        XCTAssertEqual(area.phase, .targeted(.transcript))
        XCTAssertTrue(area.performDragOperation(drag))
        await path.zone.waitForAnswer()
        XCTAssertEqual(area.phase, .accepted(.transcript))
        await path.controller.waitUntilIdle()

        let listed = try await store.list()
        let row = try XCTUnwrap(listed.first)
        XCTAssertEqual(row.progressStatus, .ready)
        XCTAssertEqual(row.title, "Client interview", "a transcript keeps its file's name")
        // Showing the list or selecting the meeting repairs titles from the
        // note's heading; the fixed "transcript only" text is not a note.
        await coordinator.repairLocalTitle(id: row.id)
        let shown = try await store.list().first { $0.id == row.id }
        XCTAssertEqual(shown?.title, "Client interview", "the name survives opening Meeting Notes")
        XCTAssertEqual(llm.prompts.count, 0, "nothing was sent to the Meeting notes model")
        XCTAssertEqual(transcriber.uploads.count, 1)
        let stored = try await store.markdown(id: row.id)
        XCTAssertEqual(stored, MeetingBYOKProcessor.transcriptOnlyMarkdown)
        let transcript = try await store.transcript(id: row.id)
        XCTAssertEqual(transcript?.map(\.text), ["We need invoices by Monday."])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagingRoot.appendingPathComponent(row.id.uuidString).path),
                       "the staged audio is released like after any finished meeting")

        // Later, from Meeting Notes: Make notes.
        let made = await coordinator.retryNotes(meetingId: row.id)
        XCTAssertTrue(made)
        XCTAssertEqual(llm.prompts.count, 1)
        XCTAssertEqual(transcriber.uploads.count, 1, "the speech provider is not asked again")
        let notes = try await store.markdown(id: row.id)
        XCTAssertEqual(notes?.contains("By Monday."), true)
    }

    /// A Transcribe file whose run was cut short is recovered as a
    /// transcript, not as notes: the choice is in the staged manifest.
    func testTheTranscribeChoiceSurvivesInTheStagedManifest() async throws {
        let file = root.appendingPathComponent("Call.wav")
        try AudioFixture.write(to: file, seconds: 1, sampleRate: 16_000, channels: 1)
        let spy = ImportSpyProcessor()
        var manifestChoice: Bool??
        let staging: URL = stagingRoot
        spy.onProcess = { event in
            let url = staging.appendingPathComponent(event.meetingId.uuidString).appendingPathComponent("manifest.json")
            let json = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any]
            manifestChoice = .some(json?["transcriptOnly"] as? Bool)
        }
        let coordinator = makeCoordinator(processor: spy)

        _ = await coordinator.importAudioFile(at: file, mode: .transcript)

        XCTAssertEqual(spy.calls.first?.event.transcriptOnly, true)
        XCTAssertEqual(manifestChoice, .some(.some(true)))
    }

    /// The island's eye is closed ("Hide Hover"): the destination
    /// takes nothing, even if a drop reaches it, and no meeting is made. The
    /// eye opened again, the same drop is taken.
    func testWithTheEyeClosedADropIsNotTakenAndNothingIsMade() async throws {
        let file = root.appendingPathComponent("Board call.wav")
        try AudioFixture.write(to: file, seconds: 1, sampleRate: 16_000, channels: 1)
        let coordinator = makeCoordinator(processor: ImportSpyProcessor())
        var eyeClosed = true
        let path = makeDropPath(coordinator: coordinator, eyeClosed: { eyeClosed })
        let area = path.area
        let drag = FakeDrag(files: [file])

        XCTAssertEqual(area.draggingEntered(drag), [])
        XCTAssertEqual(area.draggingUpdated(drag), [])
        XCTAssertFalse(area.prepareForDragOperation(drag))
        XCTAssertFalse(area.performDragOperation(drag))
        await path.controller.waitUntilIdle()
        XCTAssertEqual(area.phase, .waiting)
        XCTAssertTrue(islandStatuses.isEmpty, "the island shows nothing")
        let none = try await store.list()
        XCTAssertTrue(none.isEmpty)

        eyeClosed = false
        XCTAssertEqual(area.draggingEntered(drag), .copy)
        XCTAssertTrue(area.performDragOperation(drag))
        await path.zone.waitForAnswer()
        await path.controller.waitUntilIdle()
        let made = try await store.list()
        XCTAssertEqual(made.count, 1)
    }

    /// The council's finding: the area said "Added" by the file's type alone.
    /// A video without sound, or a file macOS cannot open, is told so in the
    /// area, in its own words; nothing is queued and the island stays empty.
    func testAFileThatCannotBecomeAMeetingIsToldSoInTheAreaNotAdded() async throws {
        let silent = root.appendingPathComponent("Screen recording.mov")
        try await VideoFixture.write(to: silent, seconds: 1, audioTracks: 0)
        let broken = root.appendingPathComponent("Call.mp4")
        try Data(repeating: 7, count: 4096).write(to: broken)
        let coordinator = makeCoordinator(processor: ImportSpyProcessor())
        let path = makeDropPath(coordinator: coordinator)

        for (file, reason) in [(silent, MeetingAudioImportError.noAudio), (broken, .unreadable)] {
            path.area.reset()
            let drag = FakeDrag(files: [file], at: NSPoint(x: 60, y: 40))
            XCTAssertEqual(path.area.draggingEntered(drag), .copy, "by its type it looks like a recording")
            XCTAssertTrue(path.area.performDragOperation(drag))
            await path.zone.waitForAnswer()
            XCTAssertEqual(path.area.phase, .refused(.transcript, reason))
            XCTAssertEqual(path.area.box(.transcript).title, "Not added")
        }
        XCTAssertFalse(path.controller.isWorking)
        XCTAssertTrue(islandStatuses.isEmpty)
        let rows = try await store.list()
        XCTAssertTrue(rows.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)
        XCTAssertTrue(left.isEmpty, "nothing was staged")
    }

    /// One good file among bad ones: the drop is taken, the bad file's reason
    /// comes in the island afterwards.
    func testADropWithOneGoodFileIsTaken() async throws {
        let good = root.appendingPathComponent("Call.wav")
        try AudioFixture.write(to: good, seconds: 1, sampleRate: 16_000, channels: 1)
        let silent = root.appendingPathComponent("Screen.mov")
        try await VideoFixture.write(to: silent, seconds: 1, audioTracks: 0)
        let coordinator = makeCoordinator(processor: ImportSpyProcessor())
        let path = makeDropPath(coordinator: coordinator)
        let drag = FakeDrag(files: [silent, good], at: NSPoint(x: path.area.bounds.maxX - 60, y: 40))

        XCTAssertTrue(path.area.performDragOperation(drag))
        await path.zone.waitForAnswer()
        XCTAssertEqual(path.area.phase, .accepted(.notes))
        await path.controller.waitUntilIdle()

        XCTAssertEqual(islandStatuses.compactMap { $0 }.last, .refused(.noAudio))
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 1)
    }

    /// Quit (or a restart for an update) right after "Added", before the
    /// file's turn at the provider: the staged file is found at the next
    /// launch and becomes the meeting it was asked to be.
    func testAStagedFileSurvivesAQuitAndBecomesItsMeetingAtTheNextLaunch() async throws {
        let file = root.appendingPathComponent("Quarterly review.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 16_000, channels: 1)
        let before = makeCoordinator(processor: ImportSpyProcessor())
        guard case .success(let recordingId) = await before.stageAudioFile(at: file, mode: .transcript) else {
            return XCTFail("the file should be staged")
        }
        let none = try await store.list()
        XCTAssertTrue(none.isEmpty, "nothing has reached the provider yet")

        // The next launch: a new coordinator over the same staging folder.
        let spy = ImportSpyProcessor()
        let after = makeCoordinator(processor: spy)
        await after.recoverFinalizeManifestsOnLaunch()
        await waitFor { !spy.calls.isEmpty }

        XCTAssertEqual(spy.calls.first?.event.meetingId, recordingId)
        XCTAssertEqual(spy.calls.first?.event.transcriptOnly, true, "the box it was put in is remembered")
        XCTAssertEqual(spy.calls.first?.event.sourceTitle, "Quarterly review")
    }

    /// The meeting is dated by the drop, but the notes model is not told that
    /// the conversation happened then.
    func testTheNotesPromptDoesNotPresentTheDropAsTheTimeOfTheConversation() async throws {
        let file = root.appendingPathComponent("Old call.wav")
        try AudioFixture.write(to: file, seconds: 2, sampleRate: 16_000, channels: 1)
        let transcriber = UploadCheckingTranscriber(segments: [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 2, text: "Hello."),
        ])
        let llm = NoteLLMClient(note: "<!-- protocol:v1 -->\n# Old call\n\nHello.\n\n## Tasks\n- None")
        let coordinator = makeCoordinator(processor: makeRealProcessor(transcriber: transcriber, llm: llm))

        _ = await coordinator.importAudioFile(at: file)

        let prompt = try XCTUnwrap(llm.prompts.first)
        XCTAssertTrue(prompt.contains("added from a file"))
        XCTAssertFalse(prompt.contains("Started at:"))
        XCTAssertFalse(prompt.contains("Ended at:"))
    }

    private static var dropBounds: CGRect {
        let margin = MeetingFileDropZone.motionMargin
        return CGRect(origin: .zero, size: MeetingFileDropZone.areaSize)
            .insetBy(dx: -margin, dy: -margin).offsetBy(dx: margin, dy: margin)
    }

    /// The dragged files are counted once per drag, not on every move.
    func testTheDraggedFilesAreReadOncePerDrag() throws {
        let file = root.appendingPathComponent("Call.wav")
        try AudioFixture.write(to: file, seconds: 1, sampleRate: 16_000, channels: 1)
        let area = MeetingFileDropAreaView(onDrop: { _, _ in true }, onEnd: {})
        area.frame = Self.dropBounds
        let drag = FakeDrag(files: [file])

        XCTAssertEqual(area.draggingEntered(drag), .copy)
        for _ in 0..<20 { XCTAssertEqual(area.draggingUpdated(drag), .copy) }

        XCTAssertEqual(drag.pasteboardReads, 1)
    }

    /// A drag that carries no recording gets no drop offer, and nothing is made.
    func testADocumentOverTheAreaIsNotOfferedADrop() async throws {
        let file = root.appendingPathComponent("notes.txt")
        try Data("text".utf8).write(to: file)
        var dropped = false
        let area = MeetingFileDropAreaView(onDrop: { _, _ in dropped = true; return true }, onEnd: {})
        area.frame = Self.dropBounds
        let drag = FakeDrag(files: [file])

        XCTAssertEqual(area.draggingEntered(drag), [])
        XCTAssertEqual(area.draggingUpdated(drag), [])
        XCTAssertFalse(area.prepareForDragOperation(drag))
        XCTAssertEqual(area.phase, .waiting)
        XCTAssertFalse(dropped)
    }

    // MARK: - Helpers

    private func makeCoordinator(
        processor: any MeetingDirectProcessing,
        enabled: Bool = true,
        now: @escaping () -> Date = Date.init
    ) -> MeetingsCoordinator {
        let config = MeetingsConfig(defaults: defaults)
        config.isEnabled = enabled
        let staging: URL = stagingRoot
        return MeetingsCoordinator(
            config: config,
            detector: ImportStubDetector(),
            stagingRoot: { staging },
            meetingsStore: store,
            directProcessor: processor,
            // The detector's opt-in is off: a dropped file needs no detector.
            meetingsEnabled: { false },
            now: now
        )
    }

    private func makeRealProcessor(
        transcriber: UploadCheckingTranscriber, llm: NoteLLMClient, notesModel: Bool = true
    ) -> MeetingBYOKProcessor {
        let routing = AIRoutingStore(defaults: defaults)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        let meetings = FeatureRoute(account: .elevenLabs, model: "scribe_v3")
        routing.setRoute(meetings, for: .meetings)
        if let account = meetings.account.keychainAccount(in: routing) {
            try? keys.save("meetings-key", account: account)
        }
        if notesModel {
            routing.setRoute(FeatureRoute(account: .openRouter, model: "openrouter/auto"), for: .meetingNotes)
            try? keys.save("or-key", account: OpenRouterLLMKeyStore.account)
        }
        return MeetingBYOKProcessor(
            routing: routing,
            keys: keys,
            vocab: VocabularyCache(defaults: defaults),
            notesRoute: DirectLLMRouteResolver(feature: .meetingNotes, routing: routing, keys: keys),
            openRouterClient: llm,
            checks: ModelCheckStore(defaults: defaults),
            makeRecordedTranscriber: { _ in transcriber }
        )
    }

    private func waitFor(_ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

// MARK: - Fixtures

private final class SweepProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool?
    var value: Bool? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: Bool) { lock.lock(); stored = value; lock.unlock() }
}

/// Writes a 440 Hz tone with AVFoundation; no sound is played.
enum AudioFixture {
    enum Format { case wav, aac }

    static func write(
        to url: URL, seconds: Double, sampleRate: Double = 16_000, channels: UInt32 = 1, format: Format = .wav
    ) throws {
        let settings: [String: Any]
        switch format {
        case .wav:
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ]
        case .aac:
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            ]
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(seconds * file.processingFormat.sampleRate)
        guard frames > 0 else { return }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        let rate = file.processingFormat.sampleRate
        for channel in 0..<Int(file.processingFormat.channelCount) {
            let samples = try XCTUnwrap(buffer.floatChannelData?[channel])
            for frame in 0..<Int(frames) {
                samples[frame] = Float(sin(2 * Double.pi * 440 * Double(frame) / rate) * 0.5)
            }
        }
        try file.write(from: buffer)
    }
}

/// Writes a small H.264 movie (black frames) with 0, 1 or 2 sound tracks of
/// a 440 Hz tone. Nothing is shown or played.
enum VideoFixture {
    static func write(to url: URL, seconds: Double, audioTracks: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mp4" ? .mp4 : .mov)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(picture)

        // Each sound track: the compressed samples of a tone file, copied as they are.
        var sounds: [(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)] = []
        var tones: [URL] = []
        defer { tones.forEach { try? FileManager.default.removeItem(at: $0) } }
        for _ in 0..<audioTracks {
            let tone = url.deletingLastPathComponent().appendingPathComponent("tone-\(UUID().uuidString).m4a")
            try AudioFixture.write(to: tone, seconds: seconds, format: .aac)
            tones.append(tone)
            let asset = AVURLAsset(url: tone)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let track = try XCTUnwrap(tracks.first)
            let formats = try await track.load(.formatDescriptions)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: formats.first)
            writer.add(input)
            sounds.append((reader, output, input))
        }

        XCTAssertTrue(writer.startWriting(), String(describing: writer.error))
        writer.startSession(atSourceTime: .zero)
        let frames = max(2, Int(seconds * 5) + 1)
        for frame in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), 0, CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 5)))
        }
        picture.markAsFinished()
        for sound in sounds {
            XCTAssertTrue(sound.reader.startReading())
            while let sample = sound.output.copyNextSampleBuffer() {
                while !sound.input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(sound.input.append(sample), String(describing: writer.error))
            }
            sound.input.markAsFinished()
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
    }
}

/// A meeting processor that records what it was handed and stores a note the
/// way the real one does.
@MainActor
final class ImportSpyProcessor: MeetingDirectProcessing {
    struct Call {
        let event: MeetingRecorder.FinalizedEvent
        let startedAt: Date
        let endedAt: Date?
        let language: String?
        let continuation: MeetingContinuation?
    }

    var active = true
    var error: Error?
    var delay: Duration = .zero
    var onProcess: (@MainActor (MeetingRecorder.FinalizedEvent) async -> Void)?
    private(set) var calls: [Call] = []

    func shouldProcessDirectly() -> Bool { active }

    func process(
        event: MeetingRecorder.FinalizedEvent, startedAt: Date, language: String?,
        meetingsStore: MeetingsStore?, continuation: MeetingContinuation?, endedAt: Date?
    ) async throws -> UUID {
        calls.append(Call(event: event, startedAt: startedAt, endedAt: endedAt,
                          language: language, continuation: continuation))
        await onProcess?(event)
        if delay > .zero { try? await Task.sleep(for: delay) }
        if let error { throw error }
        let store = try XCTUnwrap(meetingsStore)
        let id = try await store.storeProcessedRecording(
            recordingId: event.meetingId, startedAt: startedAt,
            endedAt: endedAt ?? startedAt.addingTimeInterval(event.totalDurationSeconds),
            duration: event.totalDurationSeconds, title: "Notes",
            markdown: "<!-- protocol:v1 -->\n# Notes",
            transcript: [TranscriptSegment(speaker: nil, start: 0, end: 1, text: "Hello")],
            continuation: continuation
        )
        if let dir = event.chunkURLs.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: dir)
        }
        return id
    }
}

@MainActor
private final class ImportStubDetector: MeetingDetectorProtocol {
    func subscribe() {}
}

/// Stands in for a pre-recorded speech API: builds the real upload from the
/// staged chunks (which validates them) and answers with fixed segments.
private final class UploadCheckingTranscriber: MeetingRecordedTranscribing, @unchecked Sendable {
    let segments: [TranscriptSegment]
    private(set) var uploads: [UInt64] = []

    init(segments: [TranscriptSegment]) { self.segments = segments }

    func transcribe(chunkURLs: [URL], language: String?, terms: [String]) async throws -> SonioxMeetingTranscriber.Result {
        let upload = try XCTUnwrap(chunkURLs.first).deletingLastPathComponent()
            .appendingPathComponent("upload-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: upload) }
        uploads.append(try MeetingAudioUpload.write(chunkURLs: chunkURLs, to: upload))
        return .init(text: segments.map(\.text).joined(separator: " "), segments: segments)
    }
}

private final class NoteLLMClient: OpenRouterLLMClienting, @unchecked Sendable {
    let note: String
    private(set) var prompts: [String] = []

    init(note: String) { self.note = note }

    func listModels(endpoint: OpenAICompatibleLLMEndpoint) async throws -> [OpenRouterModelOption] { [] }

    func complete(endpoint: OpenAICompatibleLLMEndpoint, model: String, messages: [OpenRouterChatMessage]) async throws -> String {
        prompts.append(messages.map(\.content).joined(separator: "\n"))
        return note
    }
}

/// A drag as AppKit hands it to a destination: only the pasteboard and the
/// pointer matter here.
final class FakeDrag: NSObject, NSDraggingInfo {

    let draggingLocation: NSPoint
    private let pasteboard: NSPasteboard
    private(set) var pasteboardReads = 0
    private static var nextSequence = 100
    let draggingSequenceNumber: Int
    var draggingPasteboard: NSPasteboard {
        pasteboardReads += 1
        return pasteboard
    }

    init(files: [URL], at location: NSPoint = NSPoint(x: 150, y: 40)) {
        draggingLocation = location
        Self.nextSequence += 1
        draggingSequenceNumber = Self.nextSequence
        pasteboard = NSPasteboard(name: NSPasteboard.Name("whytap-test-drag-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects(files.map { $0 as NSURL })
    }

    deinit { pasteboard.releaseGlobally() }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
