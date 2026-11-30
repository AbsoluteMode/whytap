import XCTest
@testable import Sidekey

/// What the island shows for audio files dropped on it, and the queue behind it.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
@MainActor
final class MeetingFileImportControllerTests: XCTestCase {
    private var statuses: [MeetingImportIslandStatus?] = []
    private var imported: [URL] = []
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var outcomes: [URL: MeetingsCoordinator.AudioImportOutcome] = [:]

    private let first = URL(fileURLWithPath: "/tmp/first.m4a")
    private let second = URL(fileURLWithPath: "/tmp/second.mp3")
    private let third = URL(fileURLWithPath: "/tmp/third.wav")

    private func makeController(
        gated: Bool = false, resultDuration: Duration = .seconds(60)
    ) -> MeetingFileImportController {
        MeetingFileImportController(
            importFile: { [unowned self] url in
                self.imported.append(url)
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

    /// The owner's picture: drop → animation → check mark, then it goes.
    func testADropShowsWorkThenTheCheckMarkThenClears() async {
        let id = UUID()
        outcomes[first] = .ready(id)
        let controller = makeController(resultDuration: .milliseconds(40))

        XCTAssertTrue(controller.accept([first]))
        await controller.waitUntilIdle()
        await waitFor { self.statuses.last == .some(nil) }

        XCTAssertEqual(statuses, [.working(remaining: 1), .ready(id), nil])
        XCTAssertEqual(imported, [first])
    }

    func testSeveralFilesInOneDropAreMadeOneAfterAnother() async {
        let controller = makeController(gated: true)

        controller.accept([first, second, third])
        await waitFor { self.gates.count == 1 }
        XCTAssertEqual(imported, [first], "one file at the provider at a time")
        XCTAssertEqual(controller.status, .working(remaining: 3))
        gates.removeFirst().resume()
        await waitFor { self.gates.count == 1 }
        XCTAssertEqual(controller.status, .working(remaining: 2))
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
        XCTAssertEqual(controller.status, .working(remaining: 2))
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
        XCTAssertEqual(controller.status, .working(remaining: 1))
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

    func testDragHoverShowsTheDropHintAndGivesTheBandBack() async {
        let controller = makeController(gated: true)

        controller.setDragHovering(true)
        XCTAssertEqual(controller.status, .dropTarget)
        controller.setDragHovering(false)
        XCTAssertNil(controller.status)

        // Over a run in work the hint shows, then the work again.
        controller.accept([first])
        await waitFor { self.gates.count == 1 }
        controller.setDragHovering(true)
        XCTAssertEqual(controller.status, .dropTarget)
        controller.setDragHovering(false)
        XCTAssertEqual(controller.status, .working(remaining: 1))
        gates.removeFirst().resume()
        await controller.waitUntilIdle()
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
        XCTAssertEqual(pill(.dropTarget).label, "Drop")
        XCTAssertEqual(pill(.working(remaining: 1)).label, "Notes")
        XCTAssertEqual(pill(.working(remaining: 3)).label, "Notes 3")
        XCTAssertNil(pill(.working(remaining: 1)).systemImage, "the spinner stands in for the icon")
        XCTAssertEqual(pill(.ready(id)).label, "Ready")
        XCTAssertEqual(pill(.ready(id)).systemImage, "checkmark.circle.fill")
        XCTAssertEqual(pill(.failed(id)).label, "Failed")
        XCTAssertEqual(pill(.refused).label, "No audio")
        // A click opens the meeting behind a result, and only a result.
        XCTAssertEqual(pill(.ready(id)).meetingToOpen, id)
        XCTAssertEqual(pill(.failed(id)).meetingToOpen, id)
        XCTAssertNil(pill(.refused).meetingToOpen)
        XCTAssertTrue(pill(.refused).isResult)
        XCTAssertFalse(pill(.working(remaining: 1)).isResult)
        XCTAssertFalse(pill(.dropTarget).isResult)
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

    /// The area is something to see in each of its states.
    func testDropAreaDrawsItsStates() throws {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in false }, onEnd: {})
        view.frame = NSRect(origin: .zero, size: MeetingFileDropZone.targetFrame(
            islandFrame: NSRect(x: 0, y: 0, width: 340, height: 32)).size)
        var renders: [Data] = []
        for phase in [MeetingFileDropAreaView.Phase.waiting, .targeted, .accepted, .refused] {
            view.phase = phase
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            if let dir = ProcessInfo.processInfo.environment["WHYTAP_DROP_AREA_RENDER_DIR"] {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("drop-area-\(phase).png"))
            }
            // The plate is opaque black in the area and clear over the island.
            XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh * 3 / 4)).alphaComponent, 0.8)
            XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: 4)).alphaComponent, 0, accuracy: 0.01)
            renders.append(png)
        }
        XCTAssertEqual(Set(renders).count, 4, "waiting, targeted, accepted and refused look different")
        XCTAssertTrue(view.registeredDraggedTypes.contains(.fileURL))
    }

    /// macOS never offers a drag to a window above its own drag level, so the
    /// area must stay at or below it (build 1855 sat above and lost every drop).
    func testDropAreaStaysAtOrBelowTheSystemDragLevel() {
        XCTAssertLessThanOrEqual(MeetingFileDropZone.panelLevel.rawValue,
                                 Int(CGWindowLevelForKey(.draggingWindow)))
        XCTAssertGreaterThan(MeetingFileDropZone.panelLevel.rawValue, NSWindow.Level.mainMenu.rawValue)
    }

    /// A taken drop: the file chip travels to the island first, then the check mark.
    func testATakenDropPlaysTheFileIntoTheIslandThenTheCheckMark() async throws {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in true }, onEnd: {})
        view.reduceMotion = { false }
        view.frame = NSRect(x: 0, y: 0, width: 364, height: 124)

        view.playAccepted()

        XCTAssertNotNil(view.intakeLayer, "the file is on its way into the island")
        XCTAssertTrue(view.isSettled, "the end of the drag must not hide the area mid-flight")
        XCTAssertNotEqual(view.phase, .accepted)
        try await Task.sleep(for: .milliseconds(Int(MeetingFileDropAreaView.intakeDuration * 1000) + 250))
        XCTAssertEqual(view.phase, .accepted)
        XCTAssertNil(view.intakeLayer)
    }

    /// Reduce Motion: nothing travels, the check mark is there at once.
    func testReduceMotionShowsTheCheckMarkWithoutMovement() {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in true }, onEnd: {})
        view.reduceMotion = { true }
        view.frame = NSRect(x: 0, y: 0, width: 364, height: 124)

        view.playAccepted()

        XCTAssertNil(view.intakeLayer)
        XCTAssertEqual(view.phase, .accepted)
    }

    /// A new drag while an answer is leaving starts from a clean area.
    func testResetStopsMotionAndReturnsTheWaitingArea() {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in true }, onEnd: {})
        view.reduceMotion = { false }
        view.frame = NSRect(x: 0, y: 0, width: 364, height: 124)
        view.playAccepted()

        view.reset()

        XCTAssertNil(view.intakeLayer)
        XCTAssertFalse(view.isSettled)
        XCTAssertEqual(view.phase, .waiting)
    }

    /// "You can let go now" is its own motion: the ring breathes only while
    /// a drop will be taken, and stops when the file leaves.
    func testTheReleaseNowMotionRunsOnlyWhileTheFileIsOverTheArea() {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in true }, onEnd: {})
        view.reduceMotion = { false }
        view.frame = NSRect(x: 0, y: 0, width: 388, height: 136)
        XCTAssertNil(view.readyRing, "the area merely shown does not pulse")

        view.phase = .targeted
        XCTAssertNotNil(view.readyRing)
        XCTAssertNotNil(view.layer?.animation(forKey: "ready"), "the area lifts toward the file")

        view.phase = .waiting
        XCTAssertNil(view.readyRing)
        XCTAssertNil(view.layer?.animation(forKey: "ready"))
    }

    func testReduceMotionKeepsTheReleaseNowStateStill() {
        let view = MeetingFileDropAreaView(onHover: { _ in }, onDrop: { _ in true }, onEnd: {})
        view.reduceMotion = { true }
        view.frame = NSRect(x: 0, y: 0, width: 388, height: 136)

        view.phase = .targeted

        XCTAssertNil(view.readyRing)
        XCTAssertNil(view.layer?.animation(forKey: "ready"))
    }

    /// The island's eye closed: a dragged recording brings no area up.
    func testWithTheEyeClosedADragBringsNoAreaUp() {
        XCTAssertTrue(MeetingFileDropZone.showsArea(enabled: true, audioFiles: 1))
        XCTAssertFalse(MeetingFileDropZone.showsArea(enabled: false, audioFiles: 1))
        XCTAssertFalse(MeetingFileDropZone.showsArea(enabled: true, audioFiles: 0))
    }
}
