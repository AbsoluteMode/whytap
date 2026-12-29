import AppKit
import SwiftUI
import XCTest
@testable import Sidekey
@testable import OnboardingPreviewKit

/// Real app views and feature pickers. Creds, model checks, consent and
/// capability switches are confined to an isolated preview session.
@MainActor
final class OnboardingTaskTests: XCTestCase {
    private func session() -> OnboardingPreviewSession {
        let value = OnboardingPreviewSession(suiteName: "OnboardingTaskTests-\(UUID().uuidString)",
                                             pace: 0.01, showTour: true)
        addTeardownBlock { value.clear() }
        return value
    }

    func testSampleShortcutsOnlyBelongToTheirPageAndNeverOverrideLiveStop() {
        let lesson = OnboardingCallPractice()
        for step in OnboardingStep.allCases {
            if step != .meetingSample { XCTAssertFalse(lesson.handle(.record, on: step, recording: false)) }
            if step != .callSample { XCTAssertFalse(lesson.handle(.ask, on: step, recording: false)) }
        }
        XCTAssertFalse(lesson.handle(.record, on: .meetingSample, recording: true))
        XCTAssertEqual(lesson.meeting, .detected)
        XCTAssertTrue(lesson.handle(.record, on: .meetingSample, recording: false))
        XCTAssertEqual(lesson.meeting, .recording)
        XCTAssertFalse(lesson.handle(.record, on: .meetingSample, recording: true))
        XCTAssertEqual(lesson.meeting, .recording)
        XCTAssertTrue(lesson.handle(.record, on: .meetingSample, recording: false))
        XCTAssertEqual(lesson.meeting, .notes)
        lesson.readout.stop()
        XCTAssertEqual(lesson.meeting, .notes)
        lesson.reset(.meetingSample)
        XCTAssertFalse(lesson.readout.enabled)
        XCTAssertTrue(lesson.handle(.ask, on: .callSample, recording: false))
        XCTAssertEqual(lesson.agent, .draft)
        XCTAssertTrue(lesson.handle(.ask, on: .callSample, recording: false))
        XCTAssertEqual(lesson.agent, .shortcut)
        lesson.send()
        XCTAssertEqual(lesson.agent, .shortcut)
    }

    func testHiddenWindowNeverClaimsShortcuts() throws {
        _ = NSApplication.shared
        let model = session().model
        let controller = OnboardingJourneyWindowController(model: model, onClosed: {})
        defer { controller.window?.close() }
        model.next()
        XCTAssertEqual(model.step, .meetingSample)
        XCTAssertFalse(controller.practiceShortcut(.record))
        XCTAssertEqual(model.callPractice.meeting, .detected)
        model.next()
        XCTAssertEqual(model.step, .callSample)
        XCTAssertFalse(controller.practiceShortcut(.ask))
        XCTAssertEqual(model.callPractice.agent, .shortcut)
    }

    func testContinueVisitsEachFeatureOnceWithoutActivatingOrConfiguringAnything() throws {
        let m = session().model
        let actions = try XCTUnwrap(m.taskActions)
        var finished = 0
        m.onFinish = { finished += 1 }
        XCTAssertFalse(m.canDictate)
        XCTAssertFalse(m.canGoBack)
        XCTAssertEqual(m.steps, [.tryDrop, .meetingSample, .callSample, .thanks])
        for (index, page) in m.steps.enumerated() {
            XCTAssertEqual(m.step, page)
            XCTAssertEqual(m.canGoBack, index > 0)
            XCTAssertEqual(m.handlesDropSetup, index == 0)
            XCTAssertEqual(m.segments.count, 4)
            XCTAssertEqual(m.segments.filter { $0.state == .current }.map(\.step), [page])
            XCTAssertEqual(m.segments.filter { $0.state == .completed }.count, index)
            XCTAssertFalse(m.dwell.isCounting)
            XCTAssertNil(m.savedTask)
            XCTAssertNil(m.route?.goal)
            XCTAssertEqual(finished, 0)
            m.next()
        }
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(actions.meetingsEnabled())
        XCTAssertFalse(actions.agentEnabled())
        XCTAssertFalse(m.voice.working)
        XCTAssertFalse(m.systemAudioAsked)
        XCTAssertFalse(m.models.audioTranslate.isActive)
        XCTAssertNil(m.models.currentRoute(for: .meetings))
        XCTAssertNil(m.models.currentRoute(for: .agent))
        XCTAssertNil(m.models.currentRoute(for: .dropFast))
    }

    func testOnlyAnExplicitSetupLeavesTheTourAndBackOrDeferralReturnsToThatPage() throws {
        let m = session().model
        for (goal, page, setup) in [(OnboardingGoal.dictate, OnboardingStep.tryDrop, OnboardingStep.language),
                                    (.notes, .meetingSample, .meetingOutput),
                                    (.call, .callSample, .agentSetup)] {
            XCTAssertEqual(m.step, page)
            m.beginSetup(goal)
            XCTAssertEqual(m.step, setup)
            XCTAssertEqual(m.segments.count, 4)
            XCTAssertEqual(m.segments.filter { $0.state == .current }.map(\.step), [page])
            m.back()
            XCTAssertEqual(m.step, page)
            m.beginSetup(goal)
            m.deferSetup()
            XCTAssertEqual(m.step, page)
            XCTAssertEqual(m.steps, OnboardingTaskRoute.pages)
            m.next()
        }
        XCTAssertEqual(m.step, .thanks)
        for page in [OnboardingStep.callSample, .meetingSample, .tryDrop] {
            m.back()
            XCTAssertEqual(m.step, page)
        }
        XCTAssertFalse(m.canGoBack)
        XCTAssertFalse(m.taskActions?.meetingsEnabled() == true)
        XCTAssertFalse(m.taskActions?.agentEnabled() == true)
    }

    private func connect(_ model: OnboardingJourneyModel, feature: AIFeature) async throws {
        let speech = feature == .meetings
        let kind: AIProviderKind = speech ? .soniox : .anthropic
        let account = try XCTUnwrap(model.models.account(for: kind))
        if !model.keySaved(kind) {
            let error = await model.models.addKey("preview-key-for-tests-only-12345", kind: kind)
            XCTAssertNil(error)
            model.models.proposal = nil
        }
        let name = speech ? ModelRegistry.sonioxRecordedModel : "claude-sonnet-5-5"
        let picked = await model.models.select(model: name, account: account, for: feature)
        XCTAssertTrue(picked)
        if feature == .agent { await model.models.agentModel.useModel() }
    }

    func testMeetingNotesConfiguresOnlyMeetingModelsAndNeedsAnExplicitEnable() async throws {
        let m = session().model
        let actions = try XCTUnwrap(m.taskActions)
        m.next()
        m.beginSetup(.notes)
        XCTAssertEqual(m.step, .meetingOutput)
        m.chooseMeetingOutput(transcriptOnly: false)
        XCTAssertEqual(m.step, .meetingModels)
        try await connect(m, feature: .meetings)
        XCTAssertFalse(m.meetingModelsReady(transcriptOnly: false))
        XCTAssertTrue(m.meetingModelsReady(transcriptOnly: true))
        try await connect(m, feature: .meetingNotes)
        XCTAssertTrue(m.meetingModelsReady(transcriptOnly: false))
        XCTAssertNil(m.models.currentRoute(for: .dropFast))
        XCTAssertNil(m.models.currentRoute(for: .agent))
        m.next()
        XCTAssertEqual(m.step, .meetingReady)
        XCTAssertFalse(actions.meetingsEnabled())
        m.confirmMeetingSetup()
        XCTAssertTrue(actions.meetingsEnabled())
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertFalse(actions.agentEnabled())
        XCTAssertTrue(m.meetingsReady)
        let notes = m.models.currentRoute(for: .meetingNotes)
        m.next()
        m.back()
        XCTAssertEqual(m.steps, OnboardingTaskRoute.pages)
        XCTAssertEqual(m.models.currentRoute(for: .meetingNotes), notes)
    }

    func testTranscriptOnlyCanFinishWithoutALanguageModel() async throws {
        let m = session().model
        try await connect(m, feature: .meetings)
        m.next()
        m.beginSetup(.notes)
        m.chooseMeetingOutput(transcriptOnly: true)
        XCTAssertEqual(m.step, .meetingReady)
        m.confirmMeetingSetup()
        XCTAssertTrue(m.taskActions?.meetingsEnabled() == true)
        XCTAssertNil(m.models.currentRoute(for: .meetingNotes))
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertTrue(m.meetingsReady)
    }

    func testAgentWorksByTextAndSubtitlesRemainOptional() async throws {
        let m = session().model
        m.next()
        m.next()
        m.beginSetup(.call)
        XCTAssertEqual(m.step, .agentSetup)
        m.confirmAgentSetup()
        XCTAssertEqual(m.step, .agentSetup)
        try await connect(m, feature: .agent)
        XCTAssertTrue(m.models.agentModel.connected)
        XCTAssertFalse(m.taskActions?.agentEnabled() == true)
        m.confirmAgentSetup()
        XCTAssertTrue(m.taskActions?.agentEnabled() == true)
        XCTAssertEqual(m.step, .callContext)
        m.models.agentModel.settings.allowActions = false
        m.chooseCallContext(subtitles: true)
        XCTAssertEqual(m.step, .callContext)
        XCTAssertFalse(m.steps.contains(.callSubtitles))
        m.models.agentModel.settings.allowActions = true
        m.chooseCallContext(subtitles: true)
        XCTAssertEqual(m.step, .callSubtitles)
        XCTAssertFalse(m.models.audioTranslate.isActive)
        m.chooseCallContext(subtitles: false)
        XCTAssertEqual(m.step, .keyboard)
        XCTAssertFalse(m.steps.contains(.callSubtitles))
        m.skip()
        XCTAssertEqual(m.step, .callSample)
        XCTAssertTrue(m.agentReady)
        XCTAssertEqual(m.steps, OnboardingTaskRoute.pages)
        m.beginSetup(.call)
        XCTAssertEqual(m.step, .callContext)
        m.chooseCallContext(subtitles: false)
        XCTAssertEqual(m.step, .keyboard)
        XCTAssertNil(m.models.currentRoute(for: .meetings))
        XCTAssertFalse(m.steps.contains(.microphone))
        XCTAssertFalse(m.steps.contains(.screenRecording))
        XCTAssertFalse(m.systemAudioAsked)
    }

    func testEdgeOnlySavesAnExplicitTaskAndNeverSubmitsTwice() {
        let m = session().model
        m.saveTask("Ignored on other pages")
        XCTAssertNil(m.savedTask)
        m.next()
        m.next()
        m.next()
        m.saveTask("  ")
        XCTAssertNil(m.savedTask)
        m.saveTask("  Send the recap  ")
        m.saveTask("Do not add this twice")
        XCTAssertEqual(m.savedTask, "Send the recap")
        XCTAssertTrue(m.wasNewTask)
        m.back()
        m.next()
        XCTAssertEqual(m.savedTask, "Send the recap")
        XCTAssertEqual(m.step, .thanks)
    }

    func testToDoWritesTheRealPlannerFormatOnlyOnSubmit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("tasks.json")
        let store = PlannerStore(url: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(try OnboardingTaskActions.addTask("Invite the team", to: store))
        XCTAssertFalse(try OnboardingTaskActions.addTask("Invite the team", to: store))
        let restored = PlannerStore(url: url)
        XCTAssertEqual(restored.archive.tasks.map(\.title), ["Invite the team"])
    }

    func testOnlyTheTaskRouteSurvivesAnInterruptedFirstLaunch() throws {
        let suite = "FirstTaskBookmark-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(OnboardingLaunch.taskRoute(in: defaults, savedStep: nil).goal)
        XCTAssertNil(OnboardingLaunch.taskRoute(in: defaults, savedStep: "smartEdit").goal)
        XCTAssertEqual(OnboardingLaunch.taskRoute(in: defaults, savedStep: "source").goal, .dictate)
        let pages = OnboardingTaskRoute.pages
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "welcome", on: pages), .tryDrop)
        for step in ["tools", "toolPractice", "smartEdit"] {
            XCTAssertEqual(OnboardingLaunch.resumedStep(saved: step, on: pages), .thanks)
        }
        let route = OnboardingTaskRoute(goal: .call, needsKeyboard: true, subtitles: true)
        defaults.set(try JSONEncoder().encode(route), forKey: OnboardingLaunch.taskKey)
        defaults.set("keyboard", forKey: OnboardingLaunch.stepKey)
        let restored = OnboardingLaunch.taskRoute(in: defaults, savedStep: "keyboard")
        XCTAssertEqual(restored, route)
        XCTAssertEqual(restored.steps(dictation: []),
                       [.callSample, .callContext, .callSubtitles, .keyboard, .callQuestion])
        for page in pages {
            XCTAssertNil(OnboardingLaunch.taskRoute(in: defaults, savedStep: page.rawValue).goal)
        }
        OnboardingLaunch.finish(in: defaults)
        XCTAssertNil(defaults.data(forKey: OnboardingLaunch.taskKey))
    }
}

extension OnboardingTaskTests {
    private func registerFonts() {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Fonts")
        for name in ["InstrumentSerif-Regular", "InstrumentSerif-Italic"] {
            CTFontManagerRegisterFontsForURL(resources.appendingPathComponent(name + ".ttf") as CFURL, .process, nil)
        }
    }

    /// Deliver events only to the isolated view. An unordered hosting view
    /// lays out the rows but does not run AppKit's mouse tracking.
    func testNativeContinueReturnBackAndEditableToDo() async throws {
        _ = NSApplication.shared
        registerFonts()
        let m = session().model
        let host = NSHostingView(rootView: OnboardingJourneyView(model: m))
        let size = OnboardingJourneyView.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(65))
            }
            try await settle()
        }
        func capture(_ name: String) throws {
            guard let directory = ProcessInfo.processInfo.environment["WHYTAP_ONBOARDING_RENDER_DIR"] else { return }
            let url = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: url.appendingPathComponent("path-" + name + ".png"))
        }

        try await settle()
        XCTAssertEqual(m.step, .tryDrop)
        try await click(335, 383) // Outside the button, where the old arrow disc was.
        XCTAssertEqual(m.step, .tryDrop)
        try await click(260, 383)
        XCTAssertEqual(m.step, .meetingSample)
        func pressReturn() async throws {
            XCTAssertTrue(window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))))
            try await settle()
        }
        let practice = m.callPractice
        try capture("20-prompt")
        XCTAssertFalse(window.firstResponder is MeetingNudgeKeyHandler.KeyView)
        try await click(228, 332) // Take notes below the sample call
        try capture("21-recording")
        XCTAssertEqual(practice.meeting, .recording)
        try await click(286, 300)
        try capture("22-notes")
        XCTAssertEqual(practice.meeting, .notes)
        XCTAssertEqual(m.step, .meetingSample)
        try await pressReturn()
        XCTAssertEqual(m.step, .callSample)
        try capture("23-key")
        try await click(260, 286)
        XCTAssertEqual(practice.agent, .draft)
        if ProcessInfo.processInfo.environment["WHYTAP_ONBOARDING_RENDER_DIR"] != nil {
            try await Task.sleep(for: .milliseconds(800))
            try capture("24-composer")
        }
        try await pressReturn()
        try capture("25-answer")
        XCTAssertEqual(m.step, .callSample)
        XCTAssertEqual(practice.agent, .answer)
        try await click(33, 46)
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertEqual(practice.meeting, .detected)
        try await click(314, 332) // Skip
        try capture("26-manual")
        XCTAssertEqual(practice.meeting, .manual)
        try await click(260, 308)
        XCTAssertEqual(practice.meeting, .recording)
        XCTAssertFalse(m.voice.working)
        XCTAssertFalse(m.systemAudioAsked)
        XCTAssertFalse(m.taskActions?.meetingsEnabled() == true)
        XCTAssertFalse(m.taskActions?.agentEnabled() == true)
        try await click(260, 383)
        XCTAssertEqual(m.step, .callSample)
        XCTAssertEqual(practice.agent, .shortcut)
        try await click(260, 286)
        XCTAssertEqual(practice.agent, .draft)
        try await click(445, 286)
        XCTAssertEqual(practice.agent, .answer)
        try await click(260, 383)
        XCTAssertEqual(m.step, .thanks)
        try await click(76, 320)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("Send the layout", replacementRange: NSRange(location: 0, length: 0))
        try await settle()
        XCTAssertEqual(m.taskDraft, "Send the layout")
        XCTAssertNil(m.savedTask)
        try capture("27-typing")
        editor.insertNewline(nil)
        try await settle()
        XCTAssertEqual(m.savedTask, "Send the layout")
        XCTAssertFalse(window.isKeyWindow)
    }

    func testNativeTaskViews() async throws {
        _ = NSApplication.shared
        registerFonts()
        let m = session().model
        let controller = OnboardingJourneyWindowController(model: m, onClosed: {})
        let window = try XCTUnwrap(controller.window)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        defer { window.contentViewController = nil; window.close() }
        let output = ProcessInfo.processInfo.environment["WHYTAP_ONBOARDING_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        let frame = try XCTUnwrap(window.contentView?.superview)
        let previous = OnboardingFinaleMotion.settlesAtOnce
        OnboardingFinaleMotion.settlesAtOnce = true
        defer { OnboardingFinaleMotion.settlesAtOnce = previous }

        func snap(_ step: OnboardingStep, _ name: String) async throws {
            XCTAssertEqual(m.step, step)
            XCTAssertFalse(window.isVisible)
            frame.layoutSubtreeIfNeeded()
            guard let output else { return }
            try await Task.sleep(for: .milliseconds(620))
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            frame.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("path-" + name + ".png"))
        }
        try await snap(.tryDrop, "00-drop")
        m.beginSetup(.dictate)
        try await snap(.language, "01-language")
        m.back()
        XCTAssertEqual(m.step, .tryDrop)
        m.next()
        try await snap(.meetingSample, "02-invite")
        m.beginSetup(.notes)
        try await snap(.meetingOutput, "03-output")
        m.chooseMeetingOutput(transcriptOnly: false)
        try await snap(.meetingModels, "04-models")
        try await connect(m, feature: .meetings)
        try await connect(m, feature: .meetingNotes)
        m.next()
        try await snap(.meetingReady, "05-enable")
        m.confirmMeetingSetup()
        try await snap(.meetingSample, "06-configured")
        m.next()
        try await snap(.callSample, "07-agent")
        m.beginSetup(.call)
        try await snap(.agentSetup, "08-model")
        try await connect(m, feature: .agent)
        m.confirmAgentSetup()
        try await snap(.callContext, "09-context")
        m.chooseCallContext(subtitles: true)
        try await snap(.callSubtitles, "10-subtitles")
        m.next()
        try await snap(.keyboard, "11-keyboard")
        m.next()
        try await snap(.callQuestion, "12-ask")
        m.next()
        try await snap(.callSample, "13-connected")
        m.callPractice.compose()
        try await snap(.callSample, "18-typed")
        m.callPractice.send()
        try await snap(.callSample, "19-response")
        m.next()
        try await snap(.thanks, "14-edge")
        m.taskDraft = "Confirm the launch date with Maya"
        try await snap(.thanks, "15-entry")
        m.saveTask(m.taskDraft)
        try await snap(.thanks, "16-saved")
        m.back()
        m.back()
        m.back()
        try await snap(.tryDrop, "17-back")
    }
}
