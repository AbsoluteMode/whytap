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

    private var fullPath: [OnboardingStep] {
        [.language, .permissions, .source, .usage, .modelOffer, .tryDrop, .meetingSample, .callSample, .thanks]
    }

    private func atUsage() -> OnboardingJourneyModel {
        let m = session().model
        XCTAssertFalse(m.canGoBack)
        for step in [OnboardingStep.language, .permissions, .source] {
            XCTAssertEqual(m.step, step)
            m.next()
        }
        XCTAssertEqual(m.step, .usage)
        return m
    }

    private func fullTourAtDrop() -> OnboardingJourneyModel {
        let m = atUsage()
        m.chooseFeatures(fastOnly: false)
        XCTAssertEqual(m.step, .modelOffer)
        m.chooseLanguageModel(now: false)
        XCTAssertEqual(m.step, .tryDrop)
        XCTAssertEqual(m.steps, fullPath)
        return m
    }

    func testProgressStaysOnTheCurrentDecisionWhenAFormOpens() {
        let m = session().model
        let first = m.openingProgress
        m.next()
        XCTAssertGreaterThan(m.openingProgress, first)
        m.skip()
        let speech = m.openingProgress
        m.chooseYourKey()
        m.next()
        XCTAssertEqual(m.step, .speechKey)
        XCTAssertEqual(m.openingProgress, speech)
        m.skip()
        let choice = m.openingProgress
        XCTAssertGreaterThan(choice, speech)
        m.chooseFeatures(fastOnly: false)
        XCTAssertEqual(m.openingProgress, choice)
        m.chooseLanguageModel(now: true)
        XCTAssertEqual(m.openingProgress, choice)
        m.skip()
        XCTAssertGreaterThan(m.openingProgress, choice)
        m.next()
        let meeting = m.openingProgress
        m.beginSetup(.notes)
        XCTAssertEqual(m.openingProgress, meeting)
        m.deferSetup()
        m.next()
        m.next()
        XCTAssertEqual(m.step, .thanks)
        XCTAssertEqual(m.openingProgress, 1)
    }

    func testFastDropGoesStraightToPracticeAndEdgeWithoutAnLLM() {
        let m = atUsage()
        m.chooseFeatures(fastOnly: true)
        let fastPath: [OnboardingStep] = [.language, .permissions, .source, .usage, .tryDrop, .thanks]
        XCTAssertEqual(m.steps, fastPath)
        XCTAssertEqual(m.step, .tryDrop)
        XCTAssertTrue(SharedModelKind.llm.features.allSatisfy { m.models.currentRoute(for: $0) == nil })
        m.beginSetup(.dictate)
        XCTAssertFalse(m.steps.contains(.llmKey))
        m.deferSetup()
        XCTAssertEqual(m.steps, fastPath)
        m.next()
        XCTAssertEqual(m.step, .thanks)
        m.back()
        m.back()
        XCTAssertEqual(m.step, .usage)
        m.chooseFeatures(fastOnly: false)
        XCTAssertEqual(m.step, .modelOffer)
    }

    func testFullTourOffersTheLLMOnceAndLetsTheUserDeferFromTheKeyPage() {
        let m = atUsage()
        m.chooseFeatures(fastOnly: false)
        XCTAssertEqual(m.step, .modelOffer)
        m.chooseLanguageModel(now: true)
        XCTAssertEqual(m.step, .llmKey)
        m.skip()
        XCTAssertEqual(m.step, .tryDrop)
        XCTAssertEqual(m.steps, fullPath)
        m.next()
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertEqual(m.conversationSetup(for: .meetingSample), .setUp)
        m.next()
        XCTAssertEqual(m.step, .callSample)
        XCTAssertEqual(m.conversationSetup(for: .callSample), .setUp)
    }

    func testFullTourVisitsEachFeatureOnceWithoutActivatingOrConfiguringAnything() throws {
        let m = fullTourAtDrop()
        let actions = try XCTUnwrap(m.taskActions)
        var finished = 0
        m.onFinish = { finished += 1 }
        XCTAssertFalse(m.canDictate)
        for page in OnboardingTaskRoute.pages {
            XCTAssertEqual(m.step, page)
            XCTAssertTrue(m.canGoBack)
            XCTAssertEqual(m.handlesDropSetup, page == .tryDrop)
            XCTAssertEqual(m.segments.map(\.step), fullPath)
            XCTAssertEqual(m.segments.filter { $0.state == .current }.map(\.step), [page])
            XCTAssertEqual(m.segments.filter { $0.state == .completed }.count, try XCTUnwrap(fullPath.firstIndex(of: page)))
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
        let m = fullTourAtDrop()
        for (goal, page, setup) in [(OnboardingGoal.dictate, OnboardingStep.tryDrop, OnboardingStep.language),
                                    (.notes, .meetingSample, .meetingModels),
                                    (.call, .callSample, .agentSetup)] {
            XCTAssertEqual(m.step, page)
            m.beginSetup(goal)
            XCTAssertEqual(m.step, setup)
            XCTAssertEqual(m.segments.map(\.step), fullPath)
            XCTAssertEqual(m.segments.filter { $0.state == .current }.map(\.step), [page])
            m.back()
            XCTAssertEqual(m.step, page)
            m.beginSetup(goal)
            m.deferSetup()
            XCTAssertEqual(m.step, page)
            XCTAssertEqual(m.steps, fullPath)
            m.next()
        }
        XCTAssertEqual(m.step, .thanks)
        for page in fullPath.dropLast().reversed() {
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

    func testExistingLLMSkipsTheOfferAndKeepsFeatureSetupIndependent() async throws {
        let m = atUsage()
        try await connect(m, feature: .dropEdit)
        m.chooseFeatures(fastOnly: false)
        XCTAssertEqual(m.step, .tryDrop)
        XCTAssertFalse(m.steps.contains(.modelOffer))
        XCTAssertFalse(m.steps.contains(.llmKey))
        XCTAssertNil(m.models.currentRoute(for: .meetingNotes))
        XCTAssertNil(m.models.currentRoute(for: .agent))
        XCTAssertNil(m.models.remove(.anthropic))
        XCTAssertEqual(m.conversationSetup(for: .meetingSample), .setUp)
        XCTAssertEqual(m.conversationSetup(for: .callSample), .setUp)
    }

    func testMeetingNotesConfiguresOnlyMeetingModelsAndNeedsAnExplicitEnable() async throws {
        let m = fullTourAtDrop()
        let actions = try XCTUnwrap(m.taskActions)
        m.next()
        m.beginSetup(.notes)
        XCTAssertEqual(m.step, .meetingModels)
        XCTAssertEqual(m.steps, [.meetingSample, .meetingModels, .meetingReady])
        XCTAssertFalse(m.canEnableMeetings)
        try await connect(m, feature: .meetings)
        XCTAssertTrue(m.canEnableMeetings)
        XCTAssertTrue(m.transcriptOnly)
        try await connect(m, feature: .meetingNotes)
        XCTAssertTrue(m.canEnableMeetings)
        XCTAssertFalse(m.transcriptOnly)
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
        XCTAssertEqual(m.conversationSetup(for: .meetingSample), .ready)
        XCTAssertEqual(m.conversationSetup(for: .callSample), .setUp)
        let notes = m.models.currentRoute(for: .meetingNotes)
        m.next()
        m.back()
        XCTAssertEqual(m.steps, fullPath)
        XCTAssertEqual(m.models.currentRoute(for: .meetingNotes), notes)
    }

    func testTranscriptOnlyCanFinishWithoutALanguageModel() async throws {
        let m = fullTourAtDrop()
        try await connect(m, feature: .meetings)
        m.next()
        m.beginSetup(.notes)
        XCTAssertEqual(m.step, .meetingModels)
        XCTAssertTrue(m.canEnableMeetings)
        m.next()
        XCTAssertEqual(m.step, .meetingReady)
        XCTAssertTrue(m.transcriptOnly)
        XCTAssertFalse(m.taskActions?.meetingsEnabled() == true)
        m.confirmMeetingSetup()
        XCTAssertTrue(m.taskActions?.meetingsEnabled() == true)
        XCTAssertNil(m.models.currentRoute(for: .meetingNotes))
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertTrue(m.meetingsReady)
        XCTAssertEqual(m.conversationSetup(for: .meetingSample), .setUp)
        m.beginSetup(.notes)
        XCTAssertEqual(m.step, .meetingModels)
        try await connect(m, feature: .meetingNotes)
        XCTAssertFalse(m.transcriptOnly)
        XCTAssertEqual(m.conversationSetup(for: .meetingSample), .ready)
    }

    func testReadyMeetingModelsSkipThePickersButLosingSpeechReturnsToThem() async throws {
        let m = fullTourAtDrop()
        let actions = try XCTUnwrap(m.taskActions)
        try await connect(m, feature: .meetings)
        try await connect(m, feature: .meetingNotes)
        let notes = m.models.currentRoute(for: .meetingNotes)
        m.next()
        m.beginSetup(.notes)
        XCTAssertEqual(m.step, .meetingReady)
        XCTAssertFalse(actions.meetingsEnabled())
        XCTAssertNil(m.models.remove(.soniox))
        m.confirmMeetingSetup()
        XCTAssertEqual(m.step, .meetingModels)
        XCTAssertFalse(actions.meetingsEnabled())
        XCTAssertEqual(m.models.currentRoute(for: .meetingNotes), notes)
        m.back()
        XCTAssertEqual(m.step, .meetingSample)
    }

    func testAgentWorksByTextAndSubtitlesRemainOptional() async throws {
        let m = fullTourAtDrop()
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
        XCTAssertEqual(m.step, .permissions)
        XCTAssertFalse(m.steps.contains(.callSubtitles))
        m.skip()
        XCTAssertEqual(m.step, .callSample)
        XCTAssertTrue(m.agentReady)
        XCTAssertEqual(m.conversationSetup(for: .callSample), .ready)
        XCTAssertEqual(m.steps, fullPath)
        m.beginSetup(.call)
        XCTAssertEqual(m.step, .callContext)
        m.chooseCallContext(subtitles: false)
        XCTAssertEqual(m.step, .permissions)
        XCTAssertNil(m.models.currentRoute(for: .meetings))
        XCTAssertFalse(m.steps.contains(.microphone))
        XCTAssertFalse(m.steps.contains(.screenRecording))
        XCTAssertFalse(m.systemAudioAsked)
    }

    func testEdgeOnlySavesAnExplicitTaskAndNeverSubmitsTwice() {
        let m = fullTourAtDrop()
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

    func testOldMeetingOutputBookmarkResumesAtTheModelPickers() throws {
        let suite = "MeetingBookmark-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = """
        {"goal":"notes","chooseOutput":true,"transcriptOnly":false,
         "needsSetup":true,"needsKeyboard":false,"subtitles":false}
        """
        defaults.set(Data(old.utf8), forKey: OnboardingLaunch.taskKey)
        let route = OnboardingLaunch.taskRoute(in: defaults, savedStep: "meetingOutput")
        let steps = route.steps(dictation: [])
        XCTAssertEqual(steps, [.meetingSample, .meetingModels, .meetingReady])
        XCTAssertEqual(OnboardingLaunch.resumedStep(saved: "meetingOutput", on: steps), .meetingModels)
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
                       [.callSample, .callContext, .callSubtitles, .permissions, .callQuestion])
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
        let m = fullTourAtDrop()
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
        try await click(350, 383) // Outside the visible button.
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
        try capture("20-meetings")
        try await click(441, 383)
        XCTAssertEqual(m.step, .meetingModels)
        try await click(33, 46)
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertFalse(window.firstResponder is MeetingNudgeKeyHandler.KeyView)
        try await pressReturn()
        XCTAssertEqual(m.step, .callSample)
        try capture("21-agent")
        try await click(441, 383)
        XCTAssertEqual(m.step, .agentSetup)
        try await click(33, 46)
        XCTAssertEqual(m.step, .callSample)
        try await click(33, 46)
        XCTAssertEqual(m.step, .meetingSample)
        XCTAssertFalse(m.voice.working)
        XCTAssertFalse(m.systemAudioAsked)
        XCTAssertFalse(m.taskActions?.meetingsEnabled() == true)
        XCTAssertFalse(m.taskActions?.agentEnabled() == true)
        try await click(260, 383)
        XCTAssertEqual(m.step, .callSample)
        try await pressReturn()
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
        var finished = 0
        m.onFinish = { finished += 1 }
        try await click(260, 383)
        XCTAssertEqual(finished, 1)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testNativeOptionalRequestsAndIllustratedChoices() async throws {
        _ = NSApplication.shared
        let preview = session()
        let model = preview.model
        model.next()
        XCTAssertEqual(model.step, .permissions)
        var opened: [URL] = []
        let host = NSHostingView(rootView: OnboardingJourneyView(model: model)
            .environment(\.openURL, OpenURLAction { url in
                opened.append(url)
                return .handled
            }))
        let size = OnboardingJourneyView.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else { return XCTFail("No isolated window") }

        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(65))
            }
        }

        if model.offersSystemAudio {
            try await click(445, 272)
            XCTAssertTrue(preview.askedSystemAudio)
            XCTAssertFalse(model.screenRecording.requested)
            XCTAssertFalse(model.heardSystemAudio)
            try await click(445, 327)
            XCTAssertTrue(model.screenRecording.requested)
            XCTAssertEqual(model.step, .permissions)
        }
        model.skip()
        XCTAssertEqual(model.step, .source)
        try await click(152, 214)
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertEqual(model.step, .speechKey)
        try await click(165, 214)
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("draft", replacementRange: NSRange(location: 0, length: 0))
        try await click(260, 352)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/AbsoluteMode/whytap#free-to-use"])
        XCTAssertEqual(model.step, .speechKey)
        try await click(165, 214)
        XCTAssertEqual((window.firstResponder as? NSTextView)?.string, "draft")
        model.back()
        try await click(368, 214)
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertEqual(model.step, .usage)
        try await click(150, 218)
        XCTAssertEqual(model.step, .tryDrop)
        model.back()
        try await click(370, 218)
        XCTAssertEqual(model.step, .modelOffer)
        try await click(426, 383)
        XCTAssertEqual(model.step, .tryDrop)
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
        try await snap(.language, "00a-language")
        m.next()
        try await snap(.permissions, "00b-permissions")
        m.next()
        try await snap(.source, "00c-source")
        m.next()
        try await snap(.usage, "00d-usage")
        m.chooseFeatures(fastOnly: false)
        try await snap(.modelOffer, "00e-model-offer")
        m.chooseLanguageModel(now: false)
        try await snap(.tryDrop, "00-drop")
        m.beginSetup(.dictate)
        try await snap(.language, "01-language")
        m.back()
        XCTAssertEqual(m.step, .tryDrop)
        m.next()
        try await snap(.meetingSample, "02-meetings")
        m.beginSetup(.notes)
        try await snap(.meetingModels, "03-models")
        try await connect(m, feature: .meetings)
        try await snap(.meetingModels, "04-speech")
        try await connect(m, feature: .meetingNotes)
        try await snap(.meetingModels, "04-models")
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
        try await snap(.permissions, "11-permissions")
        m.next()
        try await snap(.callQuestion, "12-ask")
        m.next()
        try await snap(.callSample, "13-connected")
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
