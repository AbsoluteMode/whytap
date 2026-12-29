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
                                             pace: 0.01, chooseTask: true)
        addTeardownBlock { value.clear() }
        return value
    }

    func testWelcomeDoesNothingUntilYouChooseAndEachPathCanGoBack() throws {
        let m = session().model
        XCTAssertEqual(m.step, .welcome)
        XCTAssertFalse(m.canGoBack)
        XCTAssertEqual(m.steps, [.welcome])
        let actions = try XCTUnwrap(m.taskActions)
        for (goal, first) in [(OnboardingGoal.dictate, OnboardingStep.language),
                              (.notes, .meetingSample), (.call, .callSample), (.tools, .tools)] {
            m.chooseGoal(goal)
            XCTAssertEqual(m.step, first)
            XCTAssertEqual(m.handlesDropSetup, goal == .dictate)
            XCTAssertEqual(m.canGoBack, true)
            XCTAssertFalse(m.segments.contains { $0.step == .welcome })
            XCTAssertEqual(m.segments.filter { $0.state == .current }.map(\.step), [first])
            if goal != .dictate {
                XCTAssertFalse(m.steps.contains(.language))
                XCTAssertFalse(m.steps.contains(.microphone))
                XCTAssertFalse(m.steps.contains(.tryDrop))
            }
            m.back()
            XCTAssertEqual(m.step, .welcome)
        }
        XCTAssertFalse(actions.meetingsEnabled())
        XCTAssertFalse(actions.agentEnabled())
        XCTAssertFalse(m.systemAudioAsked)
        XCTAssertNil(m.models.currentRoute(for: .meetings))
        XCTAssertNil(m.models.currentRoute(for: .agent))
    }

    func testExamplesAndDeferralsNeverEnableOrSendAnything() throws {
        let m = session().model
        let actions = try XCTUnwrap(m.taskActions)
        for goal in [OnboardingGoal.notes, .call] {
            m.chooseGoal(goal)
            let page = m.step
            m.revealExample()
            XCTAssertEqual(m.step, page)
            XCTAssertTrue(m.route?.sampleShown == true)
            m.deferSetup()
            XCTAssertEqual(m.step, .thanks)
            XCTAssertEqual(m.steps, [.welcome, page, .thanks])
            XCTAssertEqual(m.segments.first?.state, .bypassed)
            m.back()
            XCTAssertEqual(m.step, page)
            XCTAssertTrue(m.route?.sampleShown == true)
            m.back()
            XCTAssertFalse(m.route?.sampleShown == true)
            m.back()
            XCTAssertEqual(m.step, .welcome)
        }
        XCTAssertFalse(actions.meetingsEnabled())
        XCTAssertFalse(actions.agentEnabled())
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
        m.chooseGoal(.notes)
        m.revealExample()
        m.next()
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
        XCTAssertEqual(m.step, .thanks)
        XCTAssertFalse(actions.agentEnabled())
        let notes = m.models.currentRoute(for: .meetingNotes)
        for _ in 0..<10 where m.canGoBack { m.back() }
        m.chooseGoal(.notes)
        XCTAssertEqual(m.steps, [.welcome, .meetingSample, .meetingReady, .thanks])
        XCTAssertEqual(m.models.currentRoute(for: .meetingNotes), notes)
    }

    func testTranscriptOnlyCanFinishWithoutALanguageModel() async throws {
        let m = session().model
        try await connect(m, feature: .meetings)
        m.chooseGoal(.notes)
        m.revealExample()
        m.next()
        m.chooseMeetingOutput(transcriptOnly: true)
        XCTAssertEqual(m.step, .meetingReady)
        m.confirmMeetingSetup()
        XCTAssertTrue(m.taskActions?.meetingsEnabled() == true)
        XCTAssertNil(m.models.currentRoute(for: .meetingNotes))
        XCTAssertEqual(m.step, .thanks)
    }

    func testAgentWorksByTextAndSubtitlesRemainOptional() async throws {
        let m = session().model
        m.chooseGoal(.call)
        m.revealExample()
        m.next()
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
        XCTAssertEqual(m.step, .thanks)
        m.back()
        XCTAssertEqual(m.step, .keyboard)
        m.back()
        XCTAssertEqual(m.step, .callContext)
        m.chooseCallContext(subtitles: false)
        XCTAssertEqual(m.step, .keyboard)
        XCTAssertNil(m.models.currentRoute(for: .meetings))
        XCTAssertFalse(m.steps.contains(.microphone))
        XCTAssertFalse(m.steps.contains(.screenRecording))
        XCTAssertFalse(m.systemAudioAsked)
    }

    func testToolsSearchAndPracticeDoNotBorrowClipboardOrAskForModels() {
        let m = session().model
        m.chooseGoal(.tools)
        XCTAssertEqual(m.steps, [.welcome, .tools, .toolPractice])
        XCTAssertEqual(OnboardingTool.matching(" ToDo "), [.todo])
        XCTAssertEqual(OnboardingTool.matching("pastE"), [.history])
        XCTAssertEqual(OnboardingTool.matching("shortcut"), [.hotkeys])
        XCTAssertTrue(OnboardingTool.matching("unknown").isEmpty)
        m.chooseTool(.history)
        m.pasteExample()
        XCTAssertTrue(m.historyInserted)
        XCTAssertNil(m.savedTask)
        m.back()
        m.chooseTool(.todo)
        m.saveTask("  ")
        XCTAssertNil(m.savedTask)
        m.saveTask("  Send the recap  ")
        m.saveTask("Do not add this twice")
        XCTAssertEqual(m.savedTask, "Send the recap")
        XCTAssertTrue(m.wasNewTask)
        m.back()
        m.chooseTool(.hotkeys)
        XCTAssertEqual(m.route?.tool, .hotkeys)
        XCTAssertFalse(m.steps.contains(.thanks))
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
        XCTAssertEqual(OnboardingLaunch.taskRoute(in: defaults, savedStep: "smartEdit").goal, .dictate)
        let route = OnboardingTaskRoute(goal: .call, sampleShown: true, needsKeyboard: true, subtitles: true)
        defaults.set(try JSONEncoder().encode(route), forKey: OnboardingLaunch.taskKey)
        defaults.set("keyboard", forKey: OnboardingLaunch.stepKey)
        let restored = OnboardingLaunch.taskRoute(in: defaults, savedStep: "keyboard")
        XCTAssertEqual(restored, route)
        XCTAssertEqual(restored.steps(dictation: []),
                       [.welcome, .callSample, .callContext, .callSubtitles, .keyboard, .callQuestion, .thanks])
        OnboardingLaunch.finish(in: defaults)
        XCTAssertNil(defaults.data(forKey: OnboardingLaunch.taskKey))
    }
}

extension OnboardingTaskTests {
    /// Deliver events only to the isolated view. An unordered hosting view
    /// lays out the rows but does not run AppKit's mouse tracking.
    func testNativeRowDisclosureReturnAndBack() async throws {
        _ = NSApplication.shared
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

        try await settle()
        try await click(453, 290) // disclosure at the far end of the third row
        XCTAssertEqual(m.step, .callSample)
        XCTAssertTrue(window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))))
        try await settle()
        XCTAssertEqual(m.route?.sampleShown, true)
        try await click(33, 46)
        XCTAssertEqual(m.route?.sampleShown, false)
        try await click(33, 46)
        XCTAssertEqual(m.step, .welcome)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testNativeTaskViews() async throws {
        _ = NSApplication.shared
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Fonts")
        for name in ["InstrumentSerif-Regular", "InstrumentSerif-Italic"] {
            CTFontManagerRegisterFontsForURL(resources.appendingPathComponent(name + ".ttf") as CFURL, .process, nil)
        }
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
        func home() {
            for _ in 0..<12 where m.canGoBack { m.back() }
            XCTAssertEqual(m.step, .welcome)
        }
        try await snap(.welcome, "00-welcome")
        m.chooseGoal(.dictate)
        try await snap(.language, "01-dictate")
        home()
        m.chooseGoal(.notes)
        try await snap(.meetingSample, "02-notes")
        m.revealExample()
        try await snap(.meetingSample, "03-recap")
        m.next()
        try await snap(.meetingOutput, "04-output")
        m.chooseMeetingOutput(transcriptOnly: false)
        try await snap(.meetingModels, "05-models")
        try await connect(m, feature: .meetings)
        try await connect(m, feature: .meetingNotes)
        try await snap(.meetingModels, "06-set")
        m.next()
        try await snap(.meetingReady, "07-ready")
        m.confirmMeetingSetup()
        try await snap(.thanks, "08-notes-end")
        home()
        m.chooseGoal(.call)
        try await snap(.callSample, "09-ask")
        m.revealExample()
        try await snap(.callSample, "10-answer")
        m.next()
        try await snap(.agentSetup, "11-agent")
        try await connect(m, feature: .agent)
        try await snap(.agentSetup, "12-connected")
        m.confirmAgentSetup()
        try await snap(.callContext, "13-context")
        m.chooseCallContext(subtitles: true)
        try await snap(.callSubtitles, "14-subtitles")
        m.next()
        try await snap(.keyboard, "15-key")
        m.next()
        try await snap(.callQuestion, "16-prompt")
        m.next()
        try await snap(.thanks, "17-end")
        home()
        m.chooseGoal(.tools)
        try await snap(.tools, "18-tools")
        m.chooseTool(.todo)
        try await snap(.toolPractice, "19-task")
        m.saveTask("Invite the team")
        try await snap(.toolPractice, "20-saved")
        m.back()
        m.chooseTool(.history)
        try await snap(.toolPractice, "21-history")
        m.pasteExample()
        try await snap(.toolPractice, "22-message")
        m.back()
        m.chooseTool(.hotkeys)
        try await snap(.toolPractice, "23-shortcuts")
        home()
        try await snap(.welcome, "24-back")
    }
}
