import XCTest
@testable import Sidekey

/// What the island shows for audio files dropped on it, and the queue behind it.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileImportControllerTests: XCTestCase {
    private var statuses: [MeetingImportIslandStatus?] = []
    private var imported: [URL] = []
    private var modes: [MeetingFileImportMode] = []
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var outcomes: [URL: MeetingsCoordinator.AudioImportOutcome] = [:]

    private let first = URL(fileURLWithPath: "/tmp/first.m4a")
    private let second = URL(fileURLWithPath: "/tmp/second.mp3")
    private let third = URL(fileURLWithPath: "/tmp/third.wav")

    private func makeController(
        gated: Bool = false, resultDuration: Duration = .seconds(60)
    ) -> MeetingFileImportController {
        MeetingFileImportController(
            importFile: { [unowned self] url, mode in
                self.imported.append(url)
                self.modes.append(mode)
                if gated { await withCheckedContinuation { self.gates.append($0) } }
                return self.outcomes[url] ?? .ready(UUID())
            },
            publish: { [unowned self] in self.statuses.append($0) },
            resultDuration: resultDuration
        )
    }

    private func waitFor(_ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The owner's picture: the work runs quietly (no spinner in the island),
    /// then the check mark, then it goes.
    func testADropWorksQuietlyThenShowsTheCheckMarkThenClears() async {
        let id = UUID()
        outcomes[first] = .ready(id)
        let controller = makeController(resultDuration: .milliseconds(40))

        XCTAssertTrue(controller.accept([first]))
        await controller.waitUntilIdle()
        await waitFor { self.statuses.last == .some(nil) }

        XCTAssertEqual(statuses, [.ready(id), nil], "nothing in the island while the file is in work")
        XCTAssertEqual(imported, [first])
    }

    func testSeveralFilesInOneDropAreMadeOneAfterAnother() async {
        let controller = makeController(gated: true)

        controller.accept([first, second, third])
        await waitFor { self.gates.count == 1 }
        XCTAssertEqual(imported, [first], "one file at the provider at a time")
        XCTAssertNil(controller.status, "no sign of work in the island")
        XCTAssertEqual(controller.remaining, 3)
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        XCTAssertEqual(controller.remaining, 2)
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        gates.removeFirst().resume()
        await controller.waitUntilIdle()

        XCTAssertEqual(imported, [first, second, third])
        guard case .ready = controller.status else { return XCTFail("\(String(describing: controller.status))") }
    }

    func testASecondDropWhileOneIsInWorkJoinsTheQueue() async {
        let controller = makeController(gated: true)

        controller.accept([first])
        await waitFor { self.gates.count == 1 }
        XCTAssertTrue(controller.accept([second]))
        XCTAssertEqual(controller.remaining, 2)
        XCTAssertEqual(imported, [first], "the second file waits for the first")
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        XCTAssertEqual(imported, [first, second])
        gates.removeFirst().resume()
        await controller.waitUntilIdle()

        XCTAssertFalse(controller.isWorking)
    }

    func testADropAfterAResultStartsANewRun() async {
        let controller = makeController()
        controller.accept([first])
        await controller.waitUntilIdle()
        guard case .ready = controller.status else { return XCTFail("\(String(describing: controller.status))") }

        controller.accept([second])
        XCTAssertNil(controller.status, "the old check mark goes when new work starts")
        await controller.waitUntilIdle()

        XCTAssertEqual(imported, [first, second])
    }

    func testOnlyTheAudioFilesOfADropAreTaken() async {
        let controller = makeController()
        let video = URL(fileURLWithPath: "/tmp/slides.pdf")
        let text = URL(fileURLWithPath: "/tmp/notes.txt")

        XCTAssertTrue(controller.accept([video, first, text]))
        await controller.waitUntilIdle()

        XCTAssertEqual(imported, [first])
    }

    func testADropWithoutAudioIsRefusedAndNothingIsImported() async {
        let controller = makeController()

        XCTAssertFalse(controller.accept([URL(fileURLWithPath: "/tmp/slides.pdf")]))

        XCTAssertEqual(controller.status, .refused)
        XCTAssertEqual(imported, [])
    }

    func testAFailedMeetingShowsTheFailureMarkWithItsMeeting() async {
        let failed = UUID()
        outcomes[first] = .ready(UUID())
        outcomes[second] = .failed(failed)
        outcomes[third] = .refused(.unreadable)
        let controller = makeController()

        controller.accept([first, second, third])
        await controller.waitUntilIdle()

        XCTAssertEqual(controller.status, .failed(failed))
    }

    func testSummaryPutsFailureBeforeRefusalBeforeSuccess() {
        let ready = UUID(), failed = UUID()
        XCTAssertEqual(MeetingFileImportController.summary(of: [.ready(ready)]), .ready(ready))
        XCTAssertEqual(MeetingFileImportController.summary(of: [.ready(ready), .refused(.noAudio)]), .refused)
        XCTAssertEqual(
            MeetingFileImportController.summary(of: [.refused(.tooLong), .failed(failed), .ready(ready)]),
            .failed(failed)
        )
        XCTAssertNil(MeetingFileImportController.summary(of: []))
    }

    /// Each file keeps the box it was put in, across a queue.
    func testEachFileIsMadeTheWayItsBoxSays() async {
        let controller = makeController(gated: true)

        controller.accept([first], mode: .transcript)
        await waitFor { self.gates.count == 1 }
        controller.accept([second, third], mode: .notes)
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        gates.removeFirst().resume()
        await controller.waitUntilIdle()

        XCTAssertEqual(imported, [first, second, third])
        XCTAssertEqual(modes, [.transcript, .notes, .notes])
    }

    func testAClickDismissesTheResult() async {
        let controller = makeController()
        controller.accept([first])
        await controller.waitUntilIdle()

        controller.dismissResult()

        XCTAssertNil(controller.status)
        XCTAssertEqual(statuses.last, .some(nil))
    }

    // MARK: - The island slot

    func testPillWordsAndMarks() {
        let id = UUID()
        func pill(_ status: MeetingImportIslandStatus) -> IslandMeetingImportPill {
            IslandMeetingImportPill(status: status, onOpen: { _ in })
        }
        XCTAssertEqual(pill(.ready(id)).label, "Ready")
        XCTAssertEqual(pill(.ready(id)).systemImage, "checkmark.circle.fill")
        XCTAssertEqual(pill(.failed(id)).label, "Failed")
        XCTAssertEqual(pill(.refused).label, "No audio")
        // A click opens the meeting behind a result, and only a result.
        XCTAssertEqual(pill(.ready(id)).meetingToOpen, id)
        XCTAssertEqual(pill(.failed(id)).meetingToOpen, id)
        XCTAssertNil(pill(.refused).meetingToOpen)
        XCTAssertEqual(pill(.failed(id)).systemImage, "exclamationmark.circle.fill")
    }

    func testImportSlotYieldsToLiveMeetingLayersAndTheAgent() {
        XCTAssertTrue(IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: true, showsMeetingCountdown: false, showsMeetingRecording: false
        ))
        XCTAssertFalse(IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: false, showsMeetingCountdown: false, showsMeetingRecording: false
        ))
        XCTAssertFalse(IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: true, showsMeetingCountdown: true, showsMeetingRecording: false
        ))
        XCTAssertFalse(IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: true, showsMeetingCountdown: false, showsMeetingRecording: true
        ), "a recording keeps its timer and Stop while a dropped file is processed")
        XCTAssertFalse(IslandRightBandPriority.showsMeetingImport(
            meetingImportNonNil: true, showsMeetingCountdown: false, showsMeetingRecording: false,
            agentFlowActive: true
        ))
    }

    func testImportInTheBandKeepsTheIslandFromGoingIdle() {
        var blockers = IslandIdleBlockers(
            dropFlowActive: false, agentPhaseActive: false, agentPanelVisible: false,
            meetingSuggestionActive: false, meetingRecordingActive: false, updateAvailable: false,
            justUpdatedVisible: false, nowPlayingActive: false, rightModifierHeld: false,
            programmaticHoverExpansion: false
        )
        XCTAssertFalse(blockers.isBusy)
        blockers.meetingImportVisible = true
        XCTAssertTrue(blockers.isBusy)
    }

    func testDropAreaSitsUnderTheIslandAndThePanelCoversBoth() {
        let island = NSRect(x: 600, y: 868, width: 340, height: 32)

        let target = MeetingFileDropZone.targetFrame(islandFrame: island)

        XCTAssertEqual(target.maxY, island.maxY, "flush with the top of the screen")
        XCTAssertTrue(target.contains(island), "a drop on the island itself is taken too")
        XCTAssertEqual(target.midX, island.midX)
        XCTAssertEqual(target.height, island.height + MeetingFileDropZone.areaGap + MeetingFileDropZone.areaHeight
            + MeetingFileDropZone.motionMargin)
        // A narrow island (no notch) still gets a readable area.
        let narrow = MeetingFileDropZone.targetFrame(islandFrame: NSRect(x: 700, y: 868, width: 180, height: 32))
        XCTAssertEqual(narrow.width, MeetingFileDropZone.areaMinWidth + MeetingFileDropZone.motionMargin * 2)
        XCTAssertEqual(narrow.midX, 790)
    }

    /// The area comes up only for a drag: the button is down and the drag
    /// pasteboard was written since it went down. A plain click or a window
    /// move never shows it.
    func testOnlyADragBringsTheAreaUp() {
        XCTAssertTrue(MeetingFileDropZone.dragBegan(buttonDown: true, changeCount: 8, baseline: 7))
        XCTAssertFalse(MeetingFileDropZone.dragBegan(buttonDown: true, changeCount: 7, baseline: 7))
        XCTAssertFalse(MeetingFileDropZone.dragBegan(buttonDown: false, changeCount: 8, baseline: 7))
    }

    func testOnlyAudioFilesOfADragCount() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("whytap.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([
            URL(fileURLWithPath: "/tmp/call.m4a") as NSURL,
            URL(fileURLWithPath: "/tmp/slides.pdf") as NSURL,
        ])
        XCTAssertEqual(MeetingFileDropZone.audioFiles(on: pasteboard).map(\.lastPathComponent), ["call.m4a"])

        pasteboard.clearContents()
        pasteboard.setString("just text", forType: .string)
        XCTAssertEqual(MeetingFileDropZone.audioFiles(on: pasteboard), [])
    }

    private func makeArea(reduceMotion: Bool) -> MeetingFileDropAreaView {
        let view = MeetingFileDropAreaView(onDrop: { _, _ in true }, onEnd: {})
        view.reduceMotion = { reduceMotion }
        view.frame = NSRect(origin: .zero, size: MeetingFileDropZone.targetFrame(
            islandFrame: NSRect(x: 0, y: 0, width: 340, height: 32)).size)
        return view
    }

    /// Two boxes side by side, each something to see in each state.
    func testDropAreaDrawsItsTwoBoxesInEachState() throws {
        let view = makeArea(reduceMotion: true)
        var renders: [Data] = []
        let phases: [(String, MeetingFileDropAreaView.Phase)] = [
            ("waiting", .waiting), ("transcribe", .targeted(.transcript)), ("note", .targeted(.notes)),
            ("added", .accepted(.notes)), ("refused", .refused),
        ]
        for (name, phase) in phases {
            view.phase = phase
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            if let dir = ProcessInfo.processInfo.environment["WHYTAP_DROP_AREA_RENDER_DIR"] {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("drop-area-\(name).png"))
            }
            // Each box is an opaque plate; between them and over the island it is clear.
            for x in [rep.pixelsWide / 4, rep.pixelsWide * 3 / 4] {
                XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: x, y: rep.pixelsHigh * 3 / 4)).alphaComponent, 0.25)
            }
            XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh * 3 / 4)).alphaComponent,
                           0, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 4, y: 4)).alphaComponent, 0, accuracy: 0.01)
            renders.append(png)
        }
        XCTAssertEqual(Set(renders).count, phases.count, "every state looks different")
        XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))
    }

    /// The boxes carry the owner's words, and the word "Drop" (the name of
    /// Whytap's dictation) appears nowhere in the area.
    func testTheBoxesAreNamedTranscribeAndNoteAndNeverSayDrop() {
        let view = makeArea(reduceMotion: true)
        XCTAssertEqual(view.box(.transcript).title, "Transcribe")
        XCTAssertEqual(view.box(.notes).title, "Note")
        XCTAssertLessThan(view.box(.transcript).frame.maxX, view.box(.notes).frame.minX, "Transcribe is on the left")
        XCTAssertEqual(view.mode(at: NSPoint(x: view.bounds.midX - 1, y: 40)), .transcript)
        XCTAssertEqual(view.mode(at: NSPoint(x: view.bounds.midX + 1, y: 40)), .notes)
        XCTAssertEqual(view.mode(at: NSPoint(x: 30, y: view.bounds.maxY - 4)), .transcript,
                       "the island above a box counts for that box")
        for phase in [MeetingFileDropAreaView.Phase.waiting, .targeted(.notes), .accepted(.transcript), .refused] {
            view.phase = phase
            for mode in MeetingFileImportMode.allCases {
                let box = view.box(mode)
                XCTAssertFalse((box.title + " " + box.detail).localizedCaseInsensitiveContains("drop"))
            }
        }
        view.phase = .accepted(.transcript)
        XCTAssertEqual(view.box(.transcript).title, "Added")
        XCTAssertEqual(view.box(.notes).state, .dimmed)
    }

    /// macOS never offers a drag to a window above its own drag level, so the
    /// area must stay at or below it (build 1855 sat above and lost every drop).
    func testDropAreaStaysAtOrBelowTheSystemDragLevel() {
        XCTAssertLessThanOrEqual(MeetingFileDropZone.panelLevel.rawValue,
                                 Int(CGWindowLevelForKey(.draggingWindow)))
        XCTAssertGreaterThan(MeetingFileDropZone.panelLevel.rawValue, NSWindow.Level.mainMenu.rawValue)
    }

    /// A taken drop: the file chip travels to the island first, then the
    /// check mark lands in the box the file was put in.
    func testATakenDropPlaysTheFileIntoTheIslandThenTheCheckMark() async throws {
        let view = makeArea(reduceMotion: false)

        view.playAccepted(.transcript)

        XCTAssertNotNil(view.intakeLayer, "the file is on its way into the island")
        XCTAssertTrue(view.isSettled, "the end of the drag must not hide the area mid-flight")
        XCTAssertNotEqual(view.phase, .accepted(.transcript))
        try await Task.sleep(for: .milliseconds(Int(MeetingFileDropAreaView.intakeDuration * 1000) + 250))
        XCTAssertEqual(view.phase, .accepted(.transcript))
        XCTAssertNil(view.intakeLayer)
    }

    /// Reduce Motion: nothing travels, the check mark is there at once.
    func testReduceMotionShowsTheCheckMarkWithoutMovement() {
        let view = makeArea(reduceMotion: true)

        view.playAccepted(.notes)

        XCTAssertNil(view.intakeLayer)
        XCTAssertEqual(view.phase, .accepted(.notes))
    }

    /// A new drag while an answer is leaving starts from a clean area.
    func testResetStopsMotionAndReturnsTheWaitingArea() {
        let view = makeArea(reduceMotion: false)
        view.playAccepted(.notes)

        view.reset()

        XCTAssertNil(view.intakeLayer)
        XCTAssertFalse(view.isSettled)
        XCTAssertEqual(view.phase, .waiting)
    }

    /// "You can let go now" is its own motion, on the box under the file
    /// only; it moves with the file to the other box and stops when it leaves.
    func testTheReleaseNowMotionRunsOnlyOnTheBoxUnderTheFile() {
        let view = makeArea(reduceMotion: false)
        XCTAssertNil(view.box(.notes).readyRing, "a box merely shown does not pulse")

        view.phase = .targeted(.notes)
        XCTAssertNotNil(view.box(.notes).readyRing)
        XCTAssertTrue(view.box(.notes).isLifted, "the box lifts toward the file")
        XCTAssertNil(view.box(.transcript).readyRing)

        view.phase = .targeted(.transcript)
        XCTAssertNil(view.box(.notes).readyRing)
        XCTAssertFalse(view.box(.notes).isLifted)
        XCTAssertTrue(view.box(.transcript).isLifted)

        view.phase = .waiting
        XCTAssertNil(view.box(.transcript).readyRing)
        XCTAssertFalse(view.box(.transcript).isLifted)
    }

    /// Build 1857: the ring grew in percent, so it went out of the panel in
    /// width and was cut off. Lifted box plus ring must stay inside the panel
    /// and must not reach the other box.
    func testTheLiftAndTheRingStayInsideThePanelAndClearOfTheOtherBox() {
        for islandWidth in [180.0, 340.0, 520.0] {
            let size = MeetingFileDropZone.targetFrame(
                islandFrame: NSRect(x: 0, y: 0, width: islandWidth, height: 32)).size
            let view = MeetingFileDropAreaView(onDrop: { _, _ in true }, onEnd: {})
            view.frame = NSRect(origin: .zero, size: size)
            let left = view.boxFrame(.transcript), right = view.boxFrame(.notes)
            func reach(_ box: NSRect) -> NSRect {
                let scale = view.box(.notes).liftScale
                let spread = (MeetingFileDropBoxView.ringSpread + 1) * scale
                return box.insetBy(dx: -box.width * (scale - 1) / 2 - spread, dy: -box.height * (scale - 1) / 2 - spread)
            }
            XCTAssertTrue(view.bounds.contains(reach(left)), "island \(islandWidth)")
            XCTAssertTrue(view.bounds.contains(reach(right)), "island \(islandWidth)")
            XCTAssertLessThanOrEqual(reach(left).maxX, right.minX)
            XCTAssertGreaterThanOrEqual(reach(right).minX, left.maxX)
        }
    }

    func testReduceMotionKeepsTheReleaseNowStateStill() {
        let view = makeArea(reduceMotion: true)

        view.phase = .targeted(.notes)

        XCTAssertNil(view.box(.notes).readyRing)
        XCTAssertFalse(view.box(.notes).isLifted)
        XCTAssertEqual(view.box(.notes).state, .targeted)
    }

    /// The island's eye closed: a dragged recording brings no area up.
    func testWithTheEyeClosedADragBringsNoAreaUp() {
        XCTAssertTrue(MeetingFileDropZone.showsArea(enabled: true, audioFiles: 1))
        XCTAssertFalse(MeetingFileDropZone.showsArea(enabled: false, audioFiles: 1))
        XCTAssertFalse(MeetingFileDropZone.showsArea(enabled: true, audioFiles: 0))
    }
}
