import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Offscreen renders of the unlocked Case panel. Only pointer tests opt into
/// the guard's zero-opacity, off-display route. No visible or key windows.
@MainActor
final class IslandCaseVaultPanelLayoutTests: XCTestCase {
    private let serversID = UUID()
    private let terraID = UUID()
    private var hostWidth: CGFloat { IslandHoverPanelHitZone.hostWidth(compactWidth: 310) }

    func test_edge_case_footer_with_search_selection_after_panel_moves() async throws {
        var payload = samplePayload()
        payload.secrets.removeAll()
        payload.values.removeAll()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        payload.apps.append(.init(id: UUID(), displayName: "Whytap Agent", identity: .builtInOpenCode,
                                  defaultMode: .approve, projectModes: [:], createdAt: date))
        for index in 1...8 {
            let id = UUID()
            payload.projects.append(CaseProject(id: id, name: "Team \(index)", description: "",
                                                createdAt: date, updatedAt: date))
            let row = secret("TEST_KEY", id, date)
            payload.secrets.append(row)
            payload.values.append(CaseSecretValue(secretID: row.id, value: "placeholder"))
        }
        let edge = EdgeAnchor(side: .left, fraction: 0.88)
        let state = AppState()
        let fixture = try await PanelFixture(payload: payload, width: hostWidth, height: 671, island: state, edge: edge)
        defer { fixture.close() }
        let window = fixture.window
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else {
            return XCTFail("No isolated window")
        }
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
        fixture.settle(0.55)
        let model = fixture.viewModel
        let saved = model.registrations
        let bridge = fixture.bridge
        // At the upper left Edge places the transparent top of the host above
        // the work area. Model a panel moved back down to the work area.
        let area = CGRect(x: window.frame.minX + IslandHoverPanelHitZone.leftHostReservation(compactWidth: 310) - EdgeCommandLayout.ringInset,
                          y: window.frame.maxY - 1084, width: 1728, height: 1084)
        let fan = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false,
                                drawerOpen: true, command: .caseVault)
        let presentation = EdgePresentation(fan: fan, showsIsland: true, wide: false, leading: true)
        let actions = [(24.0, saved[0].id.uuidString), (57.0, saved[1].id.uuidString),
                       (90.0, saved[2].id.uuidString), (174.0, "allow"), (252.0, "agents")]
        for (x, target) in actions {
            let field = try XCTUnwrap(fixture.fields.first)
            fixture.type("test", in: field)
            window.makeFirstResponder(field)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            fixture.settle(0.3)
            let drawer = try XCTUnwrap(bridge.drawerFrame(in: window))
            let rect = fixture.host.convert(drawer, from: nil)
            if x == 57 {
                let scroll = try XCTUnwrap(fixture.host.hitTest(CGPoint(x: drawer.midX, y: drawer.midY))?.enclosingScrollView)
                let clip = scroll.contentView
                // LazyVStack revises its estimate as the last rows become visible.
                for _ in 0..<4 where abs(clip.documentRect.maxY - clip.bounds.maxY) > 1 {
                    clip.scroll(to: NSPoint(x: 0, y: clip.documentRect.maxY - clip.bounds.height))
                    scroll.reflectScrolledClipView(clip)
                    fixture.settle()
                }
                XCTAssertGreaterThan(clip.bounds.minY, 0)
                XCTAssertEqual(clip.bounds.maxY, clip.documentRect.maxY, accuracy: 1)
            }
            XCTAssertEqual(editor.selectedRange().length, 4)
            let layout = EdgeCommandLayout(anchor: edge, in: area, compact: edge.compactFrame(in: area),
                                           presentation: presentation, bandHeight: fixture.band.height,
                                           wingWidth: 0, answerSize: .zero)
            let visible = window.convertToScreen(drawer)
            let pointer = CGPoint(x: visible.minX + x, y: visible.minY + 22)
            XCTAssertFalse(layout.drawer.contains(pointer))
            let zone = IslandHoverPanelHitZone.onScreen(compactFrame: layout.compact, bandHeight: fixture.band.height,
                                                       commandInset: 0, edgeWindow: window)
            XCTAssertEqual(zone.drawerFrame, visible)
            let frames = IslandPanelMouseEventPolicy.activeFrames(compactFrame: layout.compact,
                expandedFrame: zone.expandedFrame, leftNotificationFrame: .zero, agentSurfaceFrames: [],
                idleHidden: false, expanded: fixture.band.expanded, notificationActive: false,
                hoverFrames: [zone.drawerFrame], showsCompact: false)
            let outside = CGPoint(x: pointer.x, y: visible.minY - 1)
            XCTAssertTrue(IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(cursor: outside, activeFrames: frames))
            XCTAssertFalse(IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(cursor: pointer, activeFrames: frames))
            let popup = EdgePopupLayout(anchor: edge, answerRing: true, occupied: [zone.drawerFrame])
            let notify = popup.place(CGSize(width: 244, height: IslandNotificationPill.pillHeight), in: area)
            XCTAssertFalse(visible.intersects(notify))
            if x == 57 {
                // A notification appeared while the query was selected and left
                // before the next click. Keep this panel off screen as well.
                let note = NSPanel(contentRect: notify, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
                note.isReleasedWhenClosed = false
                defer { note.close() }
                guard OnScreenWindowGuard.orderInBeyondEveryDisplay(note) else {
                    return XCTFail("No isolated notification")
                }
                note.setFrame(notify, display: false)
                XCTAssertFalse(note.frame.intersects(visible))
                note.orderOut(nil)
                XCTAssertFalse(note.isVisible)
                XCTAssertEqual(editor.selectedRange().length, 4)
            }
            try fixture.saveImage("case-edge-before-\(Int(x))", crop: rect)
            try fixture.click(x: rect.minX + x, y: rect.maxY - 22)
            try await Task.sleep(for: .milliseconds(150))
            fixture.settle()
            let opened = try XCTUnwrap(bridge.drawerFrame(in: window))
            try fixture.saveImage("case-edge-open-\(Int(x))", crop: fixture.host.convert(opened, from: nil))
            XCTAssertTrue(state.caseEditorBusy)
            let back = try XCTUnwrap(bridge.targetFrame(.init(back: "case:\(target)"), in: window))
            let point = CGPoint(x: back.midX, y: back.midY)
            XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
            bridge.mouseUp(at: point, in: window, allowed: true)
            fixture.settle(0.3)
            XCTAssertFalse(state.caseEditorBusy)
            XCTAssertEqual(model.registrations, saved)
            XCTAssertEqual(model.query, "test")
            XCTAssertEqual(fixture.fields.first?.stringValue, "test")
            XCTAssertFalse(window.isKeyWindow)
        }
    }

    func test_edge_case_pinned_footer_opens_only_the_chosen_agent() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120), width: hostWidth,
                                             height: 671, island: state, edge: .init(side: .left, fraction: 0.88))
        defer { fixture.close() }
        let window = fixture.window
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(window) else {
            return XCTFail("No isolated window")
        }
        let pin = IslandCasePin(projectID: serversID, pending: nil)
        state.casePin = pin
        fixture.settle(0.55)
        let saved = fixture.viewModel.registrations
        let agent = try XCTUnwrap(saved.first).id
        let bridge = fixture.bridge
        let target = try XCTUnwrap(bridge.targetFrame(.init(casePin: pin.id, action: .access(agent)), in: window))
        let point = CGPoint(x: target.midX, y: target.midY)
        let zone = IslandHoverPanelHitZone.onScreen(compactFrame: CGRect(x: 0, y: 0, width: 310, height: 38),
            bandHeight: fixture.band.height, commandInset: 0, edgeWindow: window)
        XCTAssertTrue(zone.drawerFrame.contains(window.convertPoint(toScreen: point)))
        XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
        bridge.mouseUp(at: point, in: window, allowed: true)
        fixture.settle(0.3)
        XCTAssertNotNil(bridge.targetFrame(.init(back: "case:\(agent.uuidString)"), in: window))
        XCTAssertEqual(fixture.viewModel.registrations, saved)
        XCTAssertFalse(window.isKeyWindow)
    }

    func test_allow_clicks_grant_exactly_two_keys_to_two_agents() async throws {
        var payload = samplePayload()
        payload.secrets = [payload.secrets[0], payload.secrets[2]]
        payload.values = payload.secrets.map { CaseSecretValue(secretID: $0.id, value: "placeholder") }
        let fixture = try await PanelFixture(payload: payload, width: 324, height: 320)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        fixture.settle()
        try fixture.saveImage("case-allow-entry")
        try fixture.click(x: 192, y: 298)
        try fixture.saveImage("case-allow-open")
        try fixture.click(x: 80, y: 63)
        try fixture.click(x: 238, y: 63)
        try fixture.click(x: 90, y: 171)
        try fixture.click(x: 90, y: 224)
        try fixture.saveImage("case-allow-ready")
        XCTAssertTrue(fixture.viewModel.registrations.allSatisfy { $0.allowlistedKeys == nil })
        try fixture.click(x: 259, y: 298)
        fixture.settle()
        try fixture.saveImage("case-allow-saved")
        let expected = Set(payload.secrets.map { CaseKeyGrant(projectID: $0.projectID, secretID: $0.id) })
        XCTAssertEqual(fixture.viewModel.registrations.count, 2)
        for app in fixture.viewModel.registrations {
            XCTAssertEqual(app.allowlistedKeys, expected)
            XCTAssertEqual(app.defaultMode, .approve)
        }
    }

    func test_case_pin_height_and_click_boundary_follow_zero_one_and_many_keys() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            var previous: CGFloat = 0
            for count in [0, 1, 120] {
                let state = AppState()
                let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: count), width: width,
                                                     height: 360, island: state)
                defer { fixture.close() }
                let presenter = CaseKeyDraftPresenter()
                presenter.onPresent = state.acceptCaseDraft
                XCTAssertTrue(presenter.present(projectID: serversID, name: nil, description: nil))
                fixture.settle(0.55)
                let height = try XCTUnwrap(state.casePin?.panelHeight)
                XCTAssertGreaterThan(height, previous)
                if count == 0 { XCTAssertLessThan(height, 180) }
                if count == 120 { XCTAssertEqual(height, IslandCaseVaultStyle.panelHeight) }
                previous = height
                XCTAssertEqual(fixture.band.height, height + IslandDropModeControl.detachedPanelGap)
                let compact = CGRect(x: 0, y: 500, width: width, height: 32)
                let zone = IslandHoverPanelHitZone(compactFrame: compact, bandHeight: fixture.band.height)
                let edge = compact.minY - height - IslandDropModeControl.detachedPanelGap
                XCTAssertTrue(zone.drawerFrame.contains(CGPoint(x: compact.midX, y: edge + 1)))
                XCTAssertFalse(zone.activeFrames.contains { $0.contains(CGPoint(x: compact.midX, y: edge - 1)) })
                XCTAssertEqual(fixture.fields.count, 2)
                XCTAssertTrue(fixture.fields.last is NSSecureTextField)
                try fixture.saveImage("case-height-\(count)-\(Int(width))")
            }
        }
    }

    func test_case_project_deletion_only_current_visible_question_accepts_option_y_or_n() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: samplePayload(), height: 360, island: state)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
        fixture.settle(0.5)
        let model = fixture.viewModel
        model.expandedProjectIDs.removeAll()
        fixture.settle()
        let before = model.projectSections
        XCTAssertNil(fixture.deletionTarget)
        try fixture.click(x: 283, y: 139 + EdgeCommandHeader.height)
        let original = try XCTUnwrap(fixture.deletionTarget)
        XCTAssertTrue(original.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(original.bounds))
        let window = fixture.window
        let yes = try fixture.shortcut(16)
        XCTAssertFalse(original.route(try fixture.shortcut(16, flags: []), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(16, flags: [.command, .option]), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(16, flags: [.shift, .option]), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(16, flags: [.control, .option]), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(16, repeatPress: true), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(53, flags: []), in: window))
        XCTAssertFalse(original.route(try fixture.shortcut(0), in: window))
        state.caseApprovalActive = true
        XCTAssertFalse(original.route(yes, in: window))
        state.caseApprovalActive = false
        state.agentAnswerCardHeight = 120
        XCTAssertFalse(original.route(yes, in: window))
        state.agentAnswerCardHeight = 0
        state.hotkeyRecordingActive = true
        XCTAssertFalse(original.route(yes, in: window))
        state.hotkeyRecordingActive = false
        XCTAssertTrue(original.route(try fixture.shortcut(45), in: window))
        XCTAssertFalse(original.route(yes, in: window))
        fixture.settle()
        XCTAssertNil(fixture.deletionTarget)
        XCTAssertEqual(model.projectSections, before)

        try fixture.click(x: 283, y: 139 + EdgeCommandHeader.height)
        let reopened = try XCTUnwrap(fixture.deletionTarget)
        XCTAssertFalse(reopened.route(yes, in: window), "Ignore a key press preceding this question")
        model.query = "terra"
        fixture.settle()
        XCTAssertFalse(reopened.route(try fixture.shortcut(16), in: window))
        XCTAssertNil(fixture.deletionTarget)
        model.query = ""
        fixture.settle()
        XCTAssertEqual(model.projectSections, before)
        try fixture.click(x: 283, y: 139 + EdgeCommandHeader.height)
        let live = try XCTUnwrap(fixture.deletionTarget)
        XCTAssertTrue(live.route(try fixture.shortcut(16), in: window))
        XCTAssertFalse(live.route(try fixture.shortcut(16), in: window))
        fixture.settle()
        XCTAssertEqual(model.projectSections.map(\.id), before.filter { $0.id != serversID }.map(\.id))
        try fixture.click(x: 283, y: 139 + EdgeCommandHeader.height)
        // Removing the first project changes the fitted list height. The
        // scroll view then reveals this question at a different offset.
        let question = try XCTUnwrap(fixture.deletionTarget)
        XCTAssertTrue(question.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(question.bounds))
        let bounds = fixture.host.convert(question.bounds, from: question)
        // The trailing red pill is 26 pt tall with 8 pt of outer padding.
        let confirm = CGPoint(x: bounds.maxX - 8 - 26, y: bounds.maxY - 8 - 13)
        XCTAssertTrue(fixture.host.convert(question.visibleRect, from: question).contains(confirm))
        try fixture.click(x: confirm.x, y: confirm.y)
        XCTAssertEqual(model.projectSections.map(\.id), [CaseProject.generalID])
        try fixture.click(x: 283, y: 105 + EdgeCommandHeader.height)
        let general = try XCTUnwrap(fixture.deletionTarget)
        XCTAssertTrue(general.visibleRect.insetBy(dx: -0.5, dy: -0.5).contains(general.bounds),
                      "The entire General question must remain visible. Visible \(general.visibleRect), bounds \(general.bounds), panel \(fixture.band.height)")
        try fixture.saveImage("case-general-confirm")
        XCTAssertTrue(general.route(try fixture.shortcut(45), in: window))
        fixture.settle()
        XCTAssertEqual(model.projectSections.map(\.id), [CaseProject.generalID])
        try fixture.click(x: 283, y: 105 + EdgeCommandHeader.height)
        XCTAssertTrue(try XCTUnwrap(fixture.deletionTarget).route(try fixture.shortcut(16), in: window))
        fixture.settle()
        XCTAssertTrue(model.projectSections.isEmpty)
        XCTAssertNil(fixture.deletionTarget)
        try fixture.saveImage("case-no-projects")
    }

    func test_case_project_scrolled_prompt_cannot_delete_a_project() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120), height: 360, island: state)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        let model = fixture.viewModel
        model.expandedProjectIDs = [serversID]
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
        fixture.settle(0.5)
        try fixture.click(x: 283, y: 139 + EdgeCommandHeader.height)
        let target = try XCTUnwrap(fixture.deletionTarget)
        let scroll = try XCTUnwrap(target.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 700))
        scroll.reflectScrolledClipView(scroll.contentView)
        fixture.settle()
        XCTAssertFalse(target.route(try fixture.shortcut(16), in: fixture.window))
        XCTAssertEqual(model.secretRows(inProject: serversID).count, 120)
    }

    func test_case_plugin_name_remains_editable_and_is_revalidated_on_save() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: samplePayload(), height: 360, island: state)
        defer { fixture.close() }
        let model = fixture.viewModel
        let presenter = CaseKeyDraftPresenter()
        presenter.onPresent = state.acceptCaseDraft
        XCTAssertTrue(presenter.present(projectID: serversID, name: "PRESET", description: "For deployment"))
        fixture.settle(0.5)
        let name = try XCTUnwrap(fixture.fields.first)
        let secure = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
        XCTAssertNotNil(secure.currentEditor())
        XCTAssertEqual(name.stringValue, "PRESET")
        fixture.type("fixture-value", in: secure)
        fixture.type("Netcup IP", in: name)
        try fixture.submit(secure)
        XCTAssertNil(model.lastAddedSecretID)
        XCTAssertTrue(state.caseEditorBusy)
        XCTAssertFalse(secure.stringValue.isEmpty)
        fixture.type("deploy token", in: name)
        try fixture.submit(secure)
        let saved = try XCTUnwrap(model.secretRows(inProject: serversID).first { $0.id == model.lastAddedSecretID })
        XCTAssertEqual(saved.displayName, "DEPLOY_TOKEN")
        XCTAssertEqual(saved.description, "For deployment")
        XCTAssertEqual(state.casePin?.projectID, serversID)
    }

    func test_case_project_buttons_in_collapsed_header_and_deletion() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            let state = AppState()
            let fixture = try await PanelFixture(payload: samplePayload(), width: width, height: 360, island: state)
            defer { fixture.close() }
            guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
                return XCTFail("No isolated window")
            }
            state.programmaticHoverExpansion = true
            state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
            fixture.settle(0.5)
            let model = fixture.viewModel
            model.expandedProjectIDs.removeAll()
            fixture.settle()
            try fixture.saveImage("case-project-list-\(Int(width))")
            XCTAssertEqual(model.projectSections[1].id, serversID)
            let baseline = try fixture.background(x: 160, y: 139 + Int(EdgeCommandHeader.height))
            let chevron = CGRect(x: 15, y: 131 + EdgeCommandHeader.height, width: 18, height: 16)
            let restingMark = try fixture.brightestInk(in: chevron)
            try fixture.hover(true, x: 90, y: 139 + EdgeCommandHeader.height, regions: 1)
            XCTAssertGreaterThan(try fixture.brightestInk(in: chevron), restingMark + 0.1)
            for offset in [127, 139, 151] {
                let y = offset + Int(EdgeCommandHeader.height)
                XCTAssertEqual(try fixture.background(x: 160, y: y), baseline, accuracy: 0.01)
            }
            try fixture.saveImage("case-project-hover-\(Int(width))")
            try fixture.hover(false, x: 90, y: 139 + EdgeCommandHeader.height, regions: 1)
            for offset in [105, 79, 53, 27] {
                let x = width - CGFloat(offset)
                let resting = try fixture.background(x: Int(x) + 6, y: 134 + Int(EdgeCommandHeader.height))
                try fixture.hover(true, x: x, y: 139 + EdgeCommandHeader.height, regions: 1)
                XCTAssertGreaterThan(try fixture.background(x: Int(x) + 6, y: 134 + Int(EdgeCommandHeader.height)), resting + 0.05)
                try fixture.saveImage("case-icon-\(offset)-\(Int(width))")
                try fixture.hover(false, x: x, y: 139 + EdgeCommandHeader.height, regions: 1)
            }
            XCTAssertEqual(try fixture.background(x: 160, y: 139 + Int(EdgeCommandHeader.height)), baseline, accuracy: 0.01)
            try fixture.point(.leftMouseDown, x: width - 105, y: 139 + EdgeCommandHeader.height)
            try fixture.saveImage("case-star-pressed-\(Int(width))")
            try fixture.point(.leftMouseUp, x: width - 105, y: 139 + EdgeCommandHeader.height)
            fixture.settle(0.35)
            XCTAssertEqual(model.projectSections.map(\.id), [serversID, CaseProject.generalID, terraID])
            XCTAssertTrue(model.projectSections[0].isStarred)
            XCTAssertTrue(model.expandedProjectIDs.isEmpty)
            try fixture.saveImage("case-starred-\(Int(width))")
            try fixture.click(x: width - 105, y: 105 + EdgeCommandHeader.height)
            fixture.settle(0.35)
            XCTAssertEqual(model.projectSections.map(\.id), [CaseProject.generalID, serversID, terraID])
            XCTAssertFalse(model.projectSections[1].isStarred)
            try fixture.point(.leftMouseDown, x: width - 27, y: 139 + EdgeCommandHeader.height)
            try fixture.saveImage("case-project-press-\(Int(width))")
            try fixture.point(.leftMouseUp, x: width - 27, y: 139 + EdgeCommandHeader.height) // project trash
            try fixture.saveImage("case-project-delete-\(Int(width))")
            XCTAssertNotNil(fixture.deletionTarget)
            try fixture.click(x: width - 119, y: 194 + EdgeCommandHeader.height) // cancel
            XCTAssertNil(fixture.deletionTarget)
            XCTAssertTrue(model.projectSections.contains { $0.id == serversID })
            try fixture.click(x: width - 79, y: 139 + EdgeCommandHeader.height) // add even while collapsed
            XCTAssertEqual(state.casePin?.projectID, serversID)
            XCTAssertTrue(state.caseEditorBusy)
            XCTAssertEqual(fixture.fields.count, 2)
        }
    }

    func test_agent_two_keys_need_two_explicit_saves_in_the_same_pinned_project() async throws {
        var payload = samplePayload()
        payload.values = []
        payload.secrets = []
        payload.apps = [.init(id: UUID(), displayName: "Whytap Agent", identity: .builtInOpenCode,
                              defaultMode: .approve, projectModes: [:], createdAt: Date())]
        let state = AppState()
        let fixture = try await PanelFixture(payload: payload, width: 325, height: 360, island: state)
        defer { fixture.close() }
        let broker = NativeCaseFixture.makeBroker(state: state, service: fixture.service)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = NativeAgentProvider(
            keys: ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0) }), workspace: { directory },
            appControl: { broker.handleAgentTool }, sources: { nil }, usageSink: { _ in }, diagnosticsSink: { _ in })
        var answer = ""
        let stream = provider.run(prompt: "User request:\nСоздай два ключа в проекте General",
                                  resumeSessionID: nil, options: .init(model: "fixture"))
        for await event in stream {
            if case .finalAnswer(let text) = event { answer = text }
            if case .error = event { XCTFail("Local request failed") }
        }
        XCTAssertTrue(answer.contains("+ Key in General"))
        fixture.settle(0.55)
        let pin = try XCTUnwrap(state.casePin)
        XCTAssertEqual(pin.projectID, CaseProject.generalID)
        func click(_ x: CGFloat, _ y: CGFloat) throws {
            let height = try XCTUnwrap(state.casePin?.panelHeight)
            XCTAssertEqual(fixture.band.height, height + IslandDropModeControl.detachedPanelGap)
            XCTAssertLessThan(y, 32 + fixture.band.height, "The real hit zone must reach the control")
            let point = fixture.host.convert(CGPoint(x: x, y: y), to: nil)
            let bridge = fixture.bridge
            XCTAssertTrue(bridge.mouseDown(at: point, in: fixture.window, allowed: fixture.band.expanded))
            bridge.mouseUp(at: point, in: fixture.window, allowed: fixture.band.expanded)
            fixture.settle()
        }
        let model = fixture.viewModel
        for (index, name) in ["FIRST_KEY", "SECOND_KEY"].enumerated() {
            if index == 1 { try click(90, 90) } // + Key in General
            XCTAssertEqual(state.casePin?.id, pin.id)
            let nameField = try XCTUnwrap(fixture.fields.first)
            let valueField = try XCTUnwrap(fixture.fields.last as? NSSecureTextField)
            XCTAssertTrue(nameField.stringValue.isEmpty && valueField.stringValue.isEmpty)
            try fixture.saveImage("agent-key-\(index + 1)")
            fixture.type(name, in: nameField)
            fixture.type("fixture", in: valueField)
            XCTAssertEqual(model.secretRows(inProject: pin.projectID).count, index)
            try click(260, 166) // Add Key
            XCTAssertEqual(model.secretRows(inProject: pin.projectID).count, index + 1)
            XCTAssertTrue(fixture.fields.isEmpty)
            try fixture.saveImage("agent-saved-\(index + 1)")
        }
        XCTAssertEqual(state.casePin?.id, pin.id)
        XCTAssertFalse(fixture.isWindowVisible)
        XCTAssertEqual(fixture.pasteboard.writes, 0)
    }

    func test_pinned_case_handles_first_mouse_in_agent_form_without_key_window() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 0), width: 325,
                                             height: 360, island: state)
        defer { fixture.close() }
        let presenter = CaseKeyDraftPresenter()
        presenter.onPresent = state.acceptCaseDraft
        XCTAssertTrue(presenter.present(projectID: serversID, name: nil, description: "Test description"))
        fixture.settle(0.55)
        let pin = try XCTUnwrap(state.casePin)
        let window = fixture.window
        let bridge = fixture.bridge
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            fixture.host.convert(CGPoint(x: x, y: y), to: nil)
        }
        func click(_ target: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(bridge.mouseDown(at: target, in: window, allowed: fixture.band.expanded),
                          file: file, line: line)
            bridge.mouseUp(at: target, in: window, allowed: fixture.band.expanded)
            fixture.settle()
        }

        XCTAssertTrue(fixture.band.expanded)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(fixture.fields.count, 3)
        try fixture.saveImage("case-first-mouse")
        let cancel = point(190, 204)
        let cancelLabel = CGRect(x: 178, y: 197, width: 30, height: 14)
        let restingLabel = try fixture.brightestInk(in: cancelLabel)
        let resting = try fixture.background(x: 170, y: 204)
        try fixture.hover(true, x: 190, y: 204, regions: 1)
        XCTAssertGreaterThan(try fixture.brightestInk(in: cancelLabel), restingLabel + 0.05)
        XCTAssertEqual(try fixture.background(x: 170, y: 204), resting, accuracy: 0.01)
        try fixture.hover(false, x: 190, y: 204, regions: 1)
        let disabledLabel = CGRect(x: 244, y: 197, width: 30, height: 14)
        let disabled = try fixture.brightestInk(in: disabledLabel)
        try fixture.hover(true, x: 260, y: 204, regions: 1)
        XCTAssertEqual(try fixture.brightestInk(in: disabledLabel), disabled, accuracy: 0.01)
        try fixture.hover(false, x: 260, y: 204, regions: 1)
        XCTAssertFalse(bridge.mouseDown(at: point(260, 204), in: window, allowed: true), "Add needs a name and value")
        XCTAssertFalse(bridge.mouseDown(at: point(190, 130), in: window, allowed: true), "Keep text editing native")
        XCTAssertTrue(bridge.mouseDown(at: cancel, in: window, allowed: true))
        fixture.settle()
        XCTAssertTrue(state.caseEditorBusy)
        XCTAssertLessThan(try fixture.brightestInk(in: cancelLabel), restingLabel - 0.05)
        XCTAssertEqual(try fixture.background(x: 170, y: 204), resting, accuracy: 0.01)
        try fixture.saveImage("case-first-mouse-pressed")
        bridge.mouseDragged(at: point(80, 204), in: window, allowed: true)
        bridge.mouseUp(at: cancel, in: window, allowed: true)
        fixture.settle()
        XCTAssertTrue(state.caseEditorBusy, "Dragging away cancels the press")
        click(cancel)
        XCTAssertEqual(state.casePin?.id, pin.id)
        XCTAssertFalse(state.caseEditorBusy)
        XCTAssertTrue(fixture.fields.isEmpty)
        XCTAssertTrue(fixture.viewModel.secretRows(inProject: serversID).isEmpty)
        try fixture.saveImage("case-first-mouse-cancelled")
        click(point(90, 90)) // + Key
        XCTAssertEqual(fixture.fields.count, 2)
        fixture.type("FIRST_MOUSE", in: try XCTUnwrap(fixture.fields.first))
        fixture.type("fixture", in: try XCTUnwrap(fixture.fields.last as? NSSecureTextField))
        click(point(260, 166)) // Add Key
        XCTAssertEqual(fixture.viewModel.secretRows(inProject: serversID).map(\.displayName), ["FIRST_MOUSE"])
        XCTAssertTrue(fixture.fields.isEmpty)
        XCTAssertFalse(window.isKeyWindow)
        try fixture.saveImage("case-first-mouse-saved")
    }

    func test_saved_key_offers_Codex_setup_and_returns_to_the_same_project() async throws {
        for count in [0, 120] {
            let state = AppState()
            var payload = bigProjectPayload(keyCount: count)
            payload.apps = []
            let clients = FakeClientSetup()
            clients.detected = [.codex]
            if count > 0 { clients.connectProblems = ["Codex: setup failed"] }
            let fixture = try await PanelFixture(payload: payload, height: 360, island: state, clients: clients)
            defer { fixture.close() }
            guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
                return XCTFail("No isolated window")
            }
            XCTAssertTrue(state.acceptCaseDraft(.init(projectID: serversID, name: "DEPLOY_TOKEN", description: nil)))
            fixture.settle(0.5)
            let value = try XCTUnwrap(fixture.fields.last as? NSSecureTextField)
            fixture.type("fixture-only", in: value)
            try fixture.submit(value)
            fixture.settle()
            let pin = try XCTUnwrap(state.casePin)
            let model = fixture.viewModel
            XCTAssertTrue(model.registrations.isEmpty)
            XCTAssertTrue(clients.connected.isEmpty)
            try fixture.saveImage("case-saved-\(count)")
            let y = 32 + fixture.band.height - 23
            let target = fixture.host.convert(CGPoint(x: 260, y: y), to: nil)
            let label = CGRect(x: 242, y: y - 7, width: 36, height: 14)
            let restingLabel = try fixture.brightestInk(in: label)
            let resting = try fixture.background(x: 236, y: Int(y - 8))
            try fixture.hover(true, x: 260, y: y, regions: 1)
            XCTAssertGreaterThan(try fixture.brightestInk(in: label), restingLabel + 0.05)
            XCTAssertEqual(try fixture.background(x: 236, y: Int(y - 8)), resting, accuracy: 0.01)
            try fixture.hover(false, x: 260, y: y, regions: 1)
            XCTAssertTrue(fixture.bridge.mouseDown(at: target, in: fixture.window, allowed: true))
            fixture.bridge.mouseUp(at: target, in: fixture.window, allowed: true)
            fixture.settle()
            try await Task.sleep(for: .milliseconds(100))
            fixture.settle()
            XCTAssertEqual(state.casePin?.panelHeight, IslandCaseVaultStyle.panelHeight)
            XCTAssertTrue(state.caseEditorBusy)
            XCTAssertFalse(state.acceptCaseDraft(.init(projectID: serversID, name: "OTHER", description: nil)))
            try fixture.saveImage("case-choose-\(count)")
            try fixture.click(x: 150, y: 103)
            try fixture.saveImage("case-before-connect-\(count)")
            XCTAssertTrue(clients.connected.isEmpty)
            XCTAssertTrue(model.registrations.isEmpty)
            try fixture.click(x: 250, y: 338)
            try await Task.sleep(for: .milliseconds(100))
            fixture.settle()
            try fixture.saveImage("case-result-\(count)")
            let app = try XCTUnwrap(model.registrations.first)
            XCTAssertEqual(app.identity, CaseKnownClient.codex.identity)
            XCTAssertEqual(app.allowedProjectIDs, [serversID])
            XCTAssertEqual(app.defaultMode, .approve)
            XCTAssertEqual(clients.connected, [app.identity])
            if count > 0 {
                XCTAssertFalse(model.clientSetupProblems.isEmpty)
                clients.connectProblems = []
                try fixture.click(x: 245, y: 61)
                try await Task.sleep(for: .milliseconds(100))
                fixture.settle()
                XCTAssertEqual(clients.connected, [app.identity, app.identity])
                XCTAssertEqual(model.registrations, [app])
            }
            XCTAssertTrue(model.clientSetupProblems.isEmpty)
            try fixture.click(x: 155, y: 332)
            fixture.settle()
            XCTAssertFalse(state.caseEditorBusy)
            XCTAssertEqual(state.casePin?.id, pin.id)
            XCTAssertEqual(state.casePin?.panelHeight, pin.panelHeight)
            let section = try XCTUnwrap(model.projectSections.first { $0.id == serversID })
            XCTAssertEqual(section.secrets.first?.displayName, "DEPLOY_TOKEN")
            try fixture.saveImage("case-return-\(count)")
            if count == 0 {
                // A user returning with an existing registration can restore a missing plugin.
                let icon = fixture.host.convert(CGPoint(x: 24, y: y), to: nil)
                XCTAssertTrue(fixture.bridge.mouseDown(at: icon, in: fixture.window, allowed: true))
                fixture.bridge.mouseUp(at: icon, in: fixture.window, allowed: true)
                fixture.settle()
                try fixture.saveImage("case-repair")
                try fixture.click(x: 220, y: 138) // make an unsaved policy change
                try fixture.click(x: 255, y: 61) // setup must stay disabled
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(clients.connected, [app.identity])
                try fixture.click(x: 77, y: 138) // restore the saved mode
                try fixture.click(x: 255, y: 61)
                try await Task.sleep(for: .milliseconds(100))
                fixture.settle()
                XCTAssertEqual(clients.connected, [app.identity, app.identity])
                XCTAssertEqual(model.registrations, [app])
                try fixture.click(x: 155, y: 332)
                XCTAssertFalse(state.caseEditorBusy)
            }
        }
    }

    func test_pinned_case_routes_only_enabled_actions_for_the_current_key() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 1), width: 325,
                                             height: 360, island: state)
        defer { fixture.close() }
        let bridge = fixture.bridge
        let window = fixture.window
        func down(_ x: CGFloat, _ y: CGFloat) -> Bool {
            bridge.mouseDown(at: fixture.host.convert(CGPoint(x: x, y: y), to: nil),
                             in: window, allowed: fixture.band.expanded)
        }
        func up(_ x: CGFloat, _ y: CGFloat) {
            bridge.mouseUp(at: fixture.host.convert(CGPoint(x: x, y: y), to: nil),
                           in: window, allowed: fixture.band.expanded)
            fixture.settle()
        }
        XCTAssertTrue(state.acceptCaseDraft(.init(projectID: serversID, name: nil, description: nil)))
        fixture.settle(0.55)
        XCTAssertTrue(down(190, 166))
        up(190, 166) // Cancel
        XCTAssertTrue(down(272, 127))
        up(272, 127) // Copy into the stub pasteboard
        XCTAssertEqual(fixture.pasteboard.writes, 1)
        XCTAssertTrue(down(246, 127))
        up(246, 127) // Edit
        XCTAssertEqual(fixture.fields.first?.stringValue, "KEY_000")
        XCTAssertFalse(down(260, 204), "Unchanged edits cannot be saved")
        XCTAssertFalse(down(298, 248), "Cannot delete while editing")
        fixture.type("RENAMED", in: try XCTUnwrap(fixture.fields.first))
        XCTAssertTrue(down(260, 204))
        up(260, 204) // Save Changes
        XCTAssertEqual(fixture.viewModel.secretRows(inProject: serversID).first?.displayName, "RENAMED")
        XCTAssertTrue(down(298, 127))
        state.closeCasePin(try XCTUnwrap(state.casePin).id)
        fixture.settle(0.4)
        up(298, 127)
        XCTAssertEqual(fixture.viewModel.secretRows(inProject: serversID).count, 1)
        XCTAssertFalse(window.isKeyWindow)
    }

    func testEdgePinKeepsOneCloseTargetWhileOnlyTheBoundaryShowsVoice() async throws {
        try await checkPinnedClose(at: EdgeAnchor(side: .left, fraction: 0.84))
        try await checkPinnedClose(at: EdgeAnchor(side: .right, fraction: 0.5))
        try await checkPinnedClose(at: EdgeAnchor(side: .top, fraction: 0.4))
        try await checkPinnedClose(at: EdgeAnchor(side: .bottom, fraction: 0.8))
    }

    private func checkPinnedClose(at anchor: EdgeAnchor) async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 1), width: hostWidth, height: 360,
                                             island: state, edge: anchor)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        let compact = CGRect(x: IslandHoverPanelHitZone.leftHostReservation(compactWidth: 310), y: 0, width: 310, height: 38)
        let (close, unused) = compact.divided(atDistance: IslandFrameLayout.rightSideWidth,
                                             from: .minXEdge)
        // Open a fresh pin for each side of the same button.
        for x in [close.midX - 10, close.midX + 16] {
            XCTAssertTrue(state.acceptCaseDraft(.init(projectID: serversID, name: "TEST_KEY", description: nil)))
            fixture.settle(0.50)
            let pin = try XCTUnwrap(state.casePin?.id)
            XCTAssertEqual(fixture.band.presentation?.row(in: compact), close)
            XCTAssertGreaterThan(try fixture.brightestInk(in: close), 0.5)
            XCTAssertLessThan(try fixture.brightestInk(in: unused), 0.25)
            try fixture.saveImage("case-pin-\(anchor.side.rawValue)",
                                  crop: CGRect(x: compact.minX, y: 0, width: compact.width, height: 360))
            try fixture.hover(true, x: x, y: close.midY, regions: 1)
            state.phase = .recording
            fixture.settle(0.25)
            XCTAssertEqual(fixture.band.presentation?.row(in: compact), close)
            XCTAssertLessThan(try fixture.brightestInk(in: unused), 0.25)
            XCTAssertEqual(state.casePin?.id, pin)
            state.phase = .idle
            fixture.settle(0.25)
            try fixture.hover(false, x: x, y: close.midY, regions: 1)
            try fixture.click(x: x, y: close.midY)
            fixture.settle(0.40)
            XCTAssertNil(state.casePin)
            XCTAssertFalse(fixture.window.isKeyWindow)
        }
    }

    func test_pinned_case_cancel_add_again_and_explicit_close() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: samplePayload(), height: 360, island: state)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        XCTAssertFalse(fixture.window.isKeyWindow)
        XCTAssertEqual(fixture.window.alphaValue, 0)
        let presenter = CaseKeyDraftPresenter()
        presenter.onPresent = state.acceptCaseDraft
        let model = fixture.viewModel
        let before = model.projectSections
        XCTAssertTrue(presenter.present(projectID: serversID, name: "NEW_TOKEN", description: nil))
        fixture.settle(0.5)
        let pin = try XCTUnwrap(state.casePin)
        let field = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
        fixture.type("unsaved", in: field)
        try fixture.click(x: 175, y: 166) // Cancel
        XCTAssertEqual(model.inputMode, .name)
        XCTAssertEqual(state.casePin?.id, pin.id)
        XCTAssertFalse(state.caseEditorBusy)
        XCTAssertTrue(presenter.present(projectID: serversID, name: "NEW_TOKEN", description: nil))
        fixture.settle()
        XCTAssertTrue(try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField).stringValue.isEmpty)
        try fixture.click(x: 175, y: 166) // Cancel
        try fixture.click(x: 90, y: 90)   // + Key
        XCTAssertEqual(state.casePin?.id, pin.id)
        XCTAssertTrue(state.caseEditorBusy)
        XCTAssertFalse(try XCTUnwrap(fixture.fields.first) is NSSecureTextField)
        try fixture.click(x: 286, y: 16)  // ×
        fixture.settle(0.45)
        XCTAssertNil(state.casePin)
        XCTAssertEqual(model.projectSections, before)
    }

    func test_pinned_case_from_presenter_retains_input_saves_and_reopens_only_in_same_project() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            let state = AppState()
            let fixture = try await PanelFixture(payload: samplePayload(), width: width,
                                                 height: 360, island: state)
            defer { fixture.close() }
            let presenter = CaseKeyDraftPresenter()
            presenter.onPresent = state.acceptCaseDraft
            let model = fixture.viewModel
            model.query = "OPENAI"
            let id = serversID
            let count = model.secretRows(inProject: id).count
            XCTAssertTrue(presenter.present(projectID: id, name: "DEPLOY_TOKEN", description: "Deploy to staging"))
            XCTAssertFalse(presenter.present(projectID: id, name: "OTHER", description: nil))
            fixture.settle(0.65)
            let pin = try XCTUnwrap(state.casePin)
            XCTAssertEqual(pin.projectID, id)
            XCTAssertNil(pin.pending)
            XCTAssertTrue(state.caseEditorBusy)
            XCTAssertEqual(model.query, "")
            XCTAssertEqual(model.inputMode, .value(name: "DEPLOY_TOKEN", projectID: id))
            XCTAssertEqual(model.secretRows(inProject: id).count, count)
            XCTAssertEqual(fixture.fields.last?.stringValue, "Deploy to staging")
            XCTAssertFalse(fixture.isWindowVisible)
            try fixture.saveImage("case-pinned-plugin-\(Int(width))")
            let secure = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
            fixture.type("fixture-value", in: secure)
            fixture.window.makeFirstResponder(nil)
            state.setIdleVisibility(.hiddenIdle)
            state.meetingSuggestionActive = true
            state.caseApprovalActive = true
            state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .history, token: 1, isGlance: false)
            fixture.settle(0.35)
            XCTAssertFalse(presenter.present(projectID: id, name: "OTHER", description: nil))
            XCTAssertEqual(state.casePin?.id, pin.id)
            XCTAssertTrue(fixture.fields.dropFirst().first === secure)
            XCTAssertFalse(secure.stringValue.isEmpty)
            try fixture.submit(secure)
            fixture.settle(0.25)
            XCTAssertEqual(state.casePin?.id, pin.id)
            XCTAssertFalse(state.caseEditorBusy)
            XCTAssertTrue(fixture.fields.isEmpty)
            let saved = try XCTUnwrap(model.secretRows(inProject: id).first { $0.displayName == "DEPLOY_TOKEN" })
            XCTAssertEqual(saved.description, "Deploy to staging")
            XCTAssertEqual(model.secretRows(inProject: id).count, count + 1)
            try fixture.saveImage("case-pinned-saved-\(Int(width))")
            XCTAssertFalse(presenter.present(projectID: terraID, name: nil, description: nil))
            XCTAssertTrue(presenter.present(projectID: id, name: nil, description: nil))
            fixture.settle()
            XCTAssertEqual(state.casePin?.id, pin.id)
            let name = try XCTUnwrap(fixture.fields.first)
            XCTAssertFalse(name is NSSecureTextField)
            fixture.type("NEW_TOKEN", in: name)
            try fixture.saveImage("case-pinned-name-\(Int(width))")
            try fixture.submit(name)
            XCTAssertEqual(model.inputMode, .name)
            let value = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
            fixture.type("discard-this", in: value)
            state.closeCasePin(pin.id)
            fixture.settle(0.5)
            XCTAssertNil(state.casePin)
            XCTAssertFalse(state.caseEditorBusy)
            XCTAssertEqual(model.inputMode, .name)
            XCTAssertEqual(model.secretRows(inProject: id).count, count + 1)
            XCTAssertTrue(presenter.present(projectID: id, name: "NEW_TOKEN", description: nil))
            fixture.settle(0.4)
            state.closeCasePin(pin.id) // a delayed callback may not close the new opening
            XCTAssertNotNil(state.casePin)
            let nextValue = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
            XCTAssertTrue(nextValue.stringValue.isEmpty)
            fixture.type("discard-on-lock", in: nextValue)
            model.lock()
            fixture.settle(0.45)
            XCTAssertNil(state.casePin)
            XCTAssertFalse(state.caseEditorBusy)
            XCTAssertEqual(model.inputMode, .name)
            XCTAssertTrue(fixture.fields.isEmpty)
            XCTAssertFalse(model.isUnlocked)
        }
    }

    func test_pinned_case_manual_add_from_search_keeps_both_fields() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: samplePayload(), height: 360, island: state)
        defer { fixture.close() }
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        let model = fixture.viewModel
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
        fixture.settle(0.5)
        fixture.type("NETCUP_IP", in: try XCTUnwrap(fixture.fields.first))
        fixture.settle()
        try fixture.click(x: 231, y: 105 + EdgeCommandHeader.height) // + in servers
        let pin = try XCTUnwrap(state.casePin)
        XCTAssertEqual(pin.projectID, serversID)
        XCTAssertEqual(model.query, "")
        let name = try XCTUnwrap(fixture.fields.first)
        fixture.type("STAGING_API", in: name)
        fixture.window.makeFirstResponder(nil)
        state.programmaticHoverExpansion = false
        fixture.settle()
        XCTAssertTrue(name === fixture.fields.first)
        XCTAssertEqual(name.stringValue, "STAGING_API")
        XCTAssertEqual(fixture.fields.count, 2)
        let field = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
        try fixture.saveImage("case-pinned-value-310")
        fixture.type("fake-value", in: field)
        try fixture.click(x: 248, y: 166) // Add Key
        XCTAssertEqual(state.casePin?.id, pin.id)
        XCTAssertFalse(state.caseEditorBusy)
        XCTAssertTrue(model.secretRows(inProject: serversID).contains { $0.displayName == "STAGING_API" })
        XCTAssertFalse(fixture.window.isKeyWindow)
    }

    func test_pinned_case_edits_from_filtered_results_and_saves_in_place() async throws {
        let state = AppState()
        let payload = samplePayload()
        let marked = try XCTUnwrap(payload.secrets.first { $0.name == "NETCUP_IP" })
        let fixture = try await PanelFixture(payload: payload, height: 360, island: state, detectedIDs: [marked.id])
        defer { fixture.close() }
        let model = fixture.viewModel
        guard OnScreenWindowGuard.orderInBeyondEveryDisplay(fixture.window) else {
            return XCTFail("No isolated window")
        }
        state.programmaticHoverExpansion = true
        state.programmaticHoverPanelRequest = HoverPanelRequest(panel: .caseVault, token: 1, isGlance: false)
        fixture.settle(0.5)
        fixture.type("NETCUP_IP", in: try XCTUnwrap(fixture.fields.first))
        fixture.settle()
        let row = try XCTUnwrap(model.projectSections.first?.secrets.first)
        XCTAssertTrue(model.detectedInAIChat(row.id))
        try fixture.saveImage("case-pinned-search-310")
        for x in [231, 257, 283] {
            let resting = try fixture.background(x: x + 6, y: 133 + Int(EdgeCommandHeader.height))
            try fixture.hover(true, x: CGFloat(x), y: 138 + EdgeCommandHeader.height, regions: 1)
            XCTAssertGreaterThan(try fixture.background(x: x + 6, y: 133 + Int(EdgeCommandHeader.height)), resting + 0.05)
            try fixture.saveImage("case-key-icon-\(x)-310")
            try fixture.hover(false, x: CGFloat(x), y: 138 + EdgeCommandHeader.height, regions: 1)
        }
        try fixture.click(x: 234, y: 138 + EdgeCommandHeader.height)  // pencil
        fixture.settle(0.45)
        XCTAssertEqual(model.query, "")
        XCTAssertTrue(state.caseEditorBusy)
        XCTAssertEqual(fixture.fields.count, 3)
        XCTAssertEqual(fixture.fields.first?.stringValue, row.displayName)
        try fixture.saveImage("case-pinned-edit-310")
        let value = try XCTUnwrap(fixture.fields.dropFirst().first as? NSSecureTextField)
        XCTAssertTrue(value.stringValue.isEmpty)
        fixture.type("fixture-replacement", in: value)
        fixture.window.makeFirstResponder(nil)
        state.programmaticHoverExpansion = false
        fixture.settle(0.3)
        XCTAssertTrue(fixture.fields.dropFirst().first === value)
        try fixture.click(x: 245, y: 204) // Save Changes
        XCTAssertEqual(state.casePin?.projectID, serversID)
        XCTAssertFalse(state.caseEditorBusy)
        XCTAssertTrue(fixture.fields.isEmpty)
        XCTAssertEqual(model.secretRows(inProject: serversID).map(\.id).filter { $0 == row.id }.count, 1)
        XCTAssertFalse(model.detectedInAIChat(row.id))
    }

    func test_pinned_case_unknown_project_and_duplicate_never_fall_back_to_general() async throws {
        let state = AppState()
        let fixture = try await PanelFixture(payload: samplePayload(), height: 360, island: state)
        defer { fixture.close() }
        let presenter = CaseKeyDraftPresenter()
        presenter.onPresent = state.acceptCaseDraft
        let model = fixture.viewModel
        let before = model.projectSections
        XCTAssertTrue(presenter.present(projectID: UUID(), name: "MISSING", description: nil))
        fixture.settle(0.5)
        XCTAssertEqual(model.inputMode, .name)
        XCTAssertTrue(fixture.fields.isEmpty)
        state.closeCasePin(try XCTUnwrap(state.casePin).id)
        fixture.settle(0.5)
        XCTAssertTrue(presenter.present(projectID: serversID, name: "NETCUP_IP", description: nil))
        fixture.settle(0.5)
        XCTAssertEqual(model.inputMode, .name)
        let field = try XCTUnwrap(fixture.fields.first)
        XCTAssertFalse(field is NSSecureTextField)
        XCTAssertEqual(field.stringValue, "NETCUP_IP")
        XCTAssertTrue(state.caseEditorBusy)
        XCTAssertEqual(model.projectSections, before)
    }

    func test_project_form_retains_the_draft_on_error_and_submits_from_the_description() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            let fixture = try await PanelFixture(payload: samplePayload(), width: width,
                                                 height: IslandCaseVaultStyle.panelHeight, creation: .project)
            defer { fixture.close() }
            let model = fixture.viewModel
            let before = model.projectSections
            let fields = fixture.fields
            XCTAssertEqual(fields.count, 3, "Search, name, optional description")
            let name = try XCTUnwrap(fields.dropFirst().first)
            let description = try XCTUnwrap(fields.dropFirst(2).first)
            XCTAssertNotNil(name.currentEditor())
            XCTAssertEqual(name.font?.pointSize, 13)
            XCTAssertEqual(description.font?.pointSize, 13)
            XCTAssertGreaterThanOrEqual(name.frame.width, width - 65)
            try fixture.saveImage("case-project-empty-\(Int(width))")

            fixture.type("servers", in: name)
            try fixture.submit(name)
            XCTAssertEqual(model.projectSections, before, "A duplicate cannot create another project")
            XCTAssertEqual(fixture.fields.count, 3)
            XCTAssertEqual(name.stringValue, "servers")
            try fixture.saveImage("case-project-error-\(Int(width))")

            fixture.type("Northwind", in: name)
            fixture.type("Production", in: description)
            try fixture.saveImage("case-project-\(Int(width))")
            try fixture.submit(description)
            let added = try XCTUnwrap(model.projectSections.first { $0.name == "Northwind" })
            XCTAssertEqual(added.description, "Production")
            XCTAssertEqual(fixture.fields.count, 1)
            XCTAssertNotNil(fixture.fields.first?.currentEditor(), "Focus returns to search")
            XCTAssertFalse(fixture.isWindowVisible)
        }
    }

    func test_key_form_validates_current_name_and_secure_value_together_and_returns_focus_to_search() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            let projectID = CaseProject.generalID
            let fixture = try await PanelFixture(payload: samplePayload(), width: width,
                                                 height: IslandCaseVaultStyle.panelHeight, creation: .key(projectID))
            defer { fixture.close() }
            let model = fixture.viewModel
            let name = try XCTUnwrap(fixture.fields.dropFirst().first)
            XCTAssertNotNil(name.currentEditor())
            XCTAssertEqual(name.font?.pointSize, 13)
            XCTAssertFalse(name is NSSecureTextField)
            try fixture.saveImage("case-key-empty-\(Int(width))")

            let secure = try XCTUnwrap(fixture.fields.last as? NSSecureTextField)
            fixture.type("OPENAI_API_KEY", in: name)
            fixture.type("fixture-value", in: secure)
            try fixture.submit(name)
            XCTAssertEqual(model.inputMode, .name)
            XCTAssertNil(model.lastAddedSecretID)
            fixture.type("", in: secure)
            try fixture.saveImage("case-key-error-\(Int(width))")

            fixture.type("Stripe webhook", in: name)
            try fixture.saveImage("case-key-name-\(Int(width))")
            try fixture.submit(name)
            XCTAssertEqual(model.inputMode, .name)
            XCTAssertNil(model.lastAddedSecretID)
            XCTAssertNotNil(secure.currentEditor())
            XCTAssertEqual(secure.font?.pointSize, 13)
            try fixture.saveImage("case-key-value-\(Int(width))")
            fixture.type("fixture-value", in: secure)
            try fixture.submit(secure)
            XCTAssertEqual(model.inputMode, .name)
            let saved = try XCTUnwrap(model.projectSections.first?.secrets.first)
            XCTAssertEqual(saved.displayName, "STRIPE_WEBHOOK")
            XCTAssertEqual(saved.projectID, projectID)
            XCTAssertEqual(model.lastAddedSecretID, saved.id)
            XCTAssertEqual(fixture.fields.count, 1)
            XCTAssertNotNil(fixture.fields.first?.currentEditor())
            XCTAssertFalse(fixture.isWindowVisible)
        }
    }

    func test_actual_case_height_exposes_several_keys_without_overflow() async throws {
        let height = IslandCaseVaultStyle.panelHeight
        XCTAssertEqual(IslandView.hoverPanelHeight(for: .caseVault),
                       IslandDropModeControl.detachedPanelGap + height)
        for width in [CGFloat(310), CGFloat(390)] {
            let fixture = try await PanelFixture(payload: samplePayload(), width: width, height: height)
            defer { fixture.close() }
            fixture.viewModel.expandedProjectIDs.insert(serversID)
            fixture.settle()
            try fixture.saveImage("case-panel-\(Int(width))-320")
            XCTAssertFalse(fixture.isWindowVisible)
        }
    }

    func test_general_section_first_and_expanded() async throws {
        let fixture = try await PanelFixture(payload: samplePayload())
        defer { fixture.close() }
        let viewModel = fixture.viewModel

        let sections = viewModel.projectSections
        XCTAssertEqual(sections.map(\.name), ["General", "servers", "terra-hiring"],
                       "General first, then the other projects by name")
        XCTAssertEqual(sections.map(\.keyCount), [2, 2, 1])
        XCTAssertEqual(sections[0].secrets.map(\.displayName), ["OPENAI_API_KEY", "OPENROUTER_API_KEY"])

        XCTAssertTrue(IslandCaseVaultPanel.isExpanded(sections[0], expandedIDs: viewModel.expandedProjectIDs, isSearching: false),
                      "General is expanded by default")
        XCTAssertFalse(IslandCaseVaultPanel.isExpanded(sections[1], expandedIDs: viewModel.expandedProjectIDs, isSearching: false),
                       "Other projects start collapsed")
        XCTAssertEqual(IslandCaseAddKeyRow.title(projectName: "General"), "+ Key in General")

        try fixture.saveImage("case-panel-default")
        XCTAssertFalse(fixture.isWindowVisible)
    }

    func test_search_spans_every_project_and_expands_matches() async throws {
        let fixture = try await PanelFixture(payload: samplePayload())
        defer { fixture.close() }
        let viewModel = fixture.viewModel

        viewModel.query = "netcup"
        XCTAssertTrue(viewModel.isSearching)
        let sections = viewModel.projectSections
        XCTAssertEqual(sections.map(\.name), ["servers"])
        XCTAssertEqual(Set(sections[0].secrets.map(\.displayName)), ["NETCUP_IP", "NETCUP_PASSWORD"])
        XCTAssertEqual(sections[0].keyCount, 2)
        XCTAssertTrue(IslandCaseVaultPanel.isExpanded(sections[0], expandedIDs: viewModel.expandedProjectIDs, isSearching: true))
    }

    func test_project_search_renders_empty_and_populated_projects() async throws {
        for width in [CGFloat(310), CGFloat(390)] {
            let fixture = try await PanelFixture(payload: samplePayload(extraProjectName: "Новый проект"),
                                                 width: width, height: IslandCaseVaultStyle.panelHeight)
            defer { fixture.close() }
            for (query, name, expectedCount) in [("новый", "Новый проект", 0), ("servers", "servers", 2)] {
                fixture.viewModel.query = query
                fixture.settle()
                XCTAssertEqual(fixture.viewModel.projectSections.map(\.name), [name])
                XCTAssertEqual(fixture.viewModel.projectSections[0].secrets.count, expectedCount)
                try fixture.saveImage("case-project-search-\(expectedCount)-\(Int(width))")
            }
            XCTAssertFalse(fixture.isWindowVisible)
        }
    }

    func test_no_copy_all_control() throws {
        let identifiers = IslandCaseSecretRow.actions.map(\.accessibilityIdentifier)
            + IslandCaseProjectRow.actions(isStarred: false).map(\.accessibilityIdentifier)
        XCTAssertFalse(identifiers.contains { $0.lowercased().contains("all") })

        let sources = try panelSources()
        XCTAssertFalse(sources.isEmpty)
        XCTAssertFalse(sources.contains("copyAll"))
        XCTAssertFalse(sources.localizedCaseInsensitiveContains("Copy all"))
        XCTAssertFalse(sources.localizedCaseInsensitiveContains("Скопировать все"))
    }

    func test_all_projects_offer_star_and_delete_with_stable_action_positions() {
        for starred in [true, false] {
            let actions = IslandCaseProjectRow.actions(isStarred: starred)
            XCTAssertEqual(actions.map(\.accessibilityIdentifier),
                           ["case.project.star", "case.project.addKey", "case.project.edit", "case.project.delete"])
            XCTAssertEqual(actions.map(\.systemImage), [starred ? "star.fill" : "star", "plus", "pencil", "trash"])
            XCTAssertEqual(actions.first?.accessibilityLabel, starred ? "Unstar project" : "Star project")
        }
    }

    func test_case_protect_glass_only_tints_marked_rows_in_both_appearances() throws {
        let projectID = UUID()
        let names = ["DATABASE_URL", "OPENAI_API_KEY", "WHYTAP_WORKFLOW_PRODUCTION_AUTOMATION_ACCOUNT_TOKEN",
                     "GITHUB_TOKEN", "REDIS_URL"]
        let rows = names.map { CaseDisplayRow(id: UUID(), kind: .secret, displayName: $0,
                                              description: "", projectID: projectID) }
        let section = CaseProjectSection(id: projectID, name: "Whytap", description: "", keyCount: rows.count, secrets: rows)
        for dark in [true, false] {
            let list = VStack(spacing: 4) {
                IslandCaseProjectRow(section: section, isExpanded: true, isDropTargeted: false,
                                     onToggle: {}, onEdit: {}, onDelete: {})
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    IslandCaseSecretRow(row: row, detectedInAIChat: (1...3).contains(index),
                                        onEdit: {}, onCopy: {}, onDelete: {})
                        .padding(.leading, IslandCaseVaultStyle.childIndent)
                }
            }
            .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
            .padding(.vertical, 11)
            .frame(width: 310)
            .background(Color(white: dark ? 0.08 : 1))
            let output = FeaturesFixture.renderDirectory?.appendingPathComponent("glass-\(dark ? "dark" : "light").png")
            let bitmap = try FeaturesFixture.render(list, size: NSSize(width: 310, height: 212), dark: dark, to: output)
            let scale = bitmap.pixelsWide / 310
            for index in rows.indices {
                // Both reflections are inside the existing 28 pt row. Sample
                // clear of the letters and actions, including the long name.
                let y = 45 + index * 32
                let top = try XCTUnwrap(bitmap.colorAt(x: 66 * scale, y: (y + 3) * scale)?.usingColorSpace(.sRGB))
                let bottom = try XCTUnwrap(bitmap.colorAt(x: 214 * scale, y: (y + 25) * scale)?.usingColorSpace(.sRGB))
                XCTAssertEqual(top.blueComponent - top.redComponent > 0.03, (1...3).contains(index))
                XCTAssertEqual(bottom.blueComponent - bottom.greenComponent > 0.03, (1...3).contains(index))
            }
        }
    }

    func test_detection_hint_is_available_to_hover_and_voiceover() throws {
        XCTAssertEqual(IslandCaseSecretRow.detectedHint, "Detected in AI chat")
        let sources = try panelSources()
        XCTAssertTrue(sources.contains("name.help(Self.detectedHint)"))
        XCTAssertTrue(sources.contains(#".accessibilityLabel(Text(verbatim: "\(row.displayName), \(Self.detectedHint)"))"#))
        XCTAssertFalse(sources.contains("case.secret.detected"))
    }

    func test_secret_row_has_edit_copy_delete_in_that_order() {
        XCTAssertEqual(IslandCaseSecretRow.actions.map(\.accessibilityIdentifier),
                       ["case.secret.edit", "case.secret.copy", "case.secret.delete"])
        XCTAssertEqual(IslandCaseSecretRow.actions.map(\.systemImage), ["pencil", "doc.on.doc", "trash"])
    }

    func test_project_delete_confirmation_names_project_and_key_count() {
        XCTAssertEqual(IslandCaseProjectRow.deleteConfirmation(name: "servers", keyCount: 8),
                       "Delete project servers and 8 keys?")
        XCTAssertEqual(IslandCaseProjectRow.deleteConfirmation(name: "servers", keyCount: 1),
                       "Delete project servers and 1 key?")
        XCTAssertEqual(IslandCaseProjectRow.deleteConfirmation(name: "servers", keyCount: 3),
                       "Delete project servers and 3 keys?")
        XCTAssertEqual(IslandCaseProjectRow.deleteConfirmation(name: "servers", keyCount: 0),
                       "Delete project servers and 0 keys?")
        XCTAssertEqual(IslandCaseProjectRow.deleteConfirmation(name: "servers", keyCount: 21),
                       "Delete project servers and 21 keys?")
    }

    func test_access_row_opens_the_access_screen() throws {
        XCTAssertTrue(IslandCaseVaultPanel.isAccessScreenAvailable)
        let sources = try panelSources()
        XCTAssertTrue(sources.contains("IslandCaseConnectedApps"))
        XCTAssertEqual(IslandCaseConnectedApps.brandAsset(for: CaseKnownClient.claudeCode.identity), "claude-code")
        XCTAssertEqual(IslandCaseConnectedApps.brandAsset(for: CaseKnownClient.codex.identity), "codex")
    }

    func test_client_hover_uses_provider_colors() {
        XCTAssertEqual(IslandCaseConnectedApps.highlight(for: CaseKnownClient.codex.identity), .blue)
        XCTAssertEqual(IslandCaseConnectedApps.highlight(for: CaseKnownClient.claudeCode.identity), .orange)
        XCTAssertEqual(IslandCaseConnectedApps.highlight(for: CaseKnownClient.cursor.identity), .neutral)
    }

    func test_renders_at_310pt_without_horizontal_overflow() async throws {
        let width: CGFloat = 310
        // Control: the measurement does report a row that cannot fit.
        XCTAssertGreaterThan(measuredWidth(HStack(spacing: 0) { Color.red.frame(width: 400, height: 10) }, width: width), width)

        let longProject = String(repeating: "p", count: CaseProject.maxNameCharacters)
        let longKey = "K" + String(repeating: "_LONG", count: 12) + "_NAME"
        let longDescription = String(repeating: "очень длинное описание ", count: 6)
        let general = CaseProjectSection(id: CaseProject.generalID, name: "General", description: "", keyCount: 120, secrets: [])
        let long = CaseProjectSection(id: UUID(), name: longProject, description: longDescription, keyCount: 999, secrets: [])
        let secretRow = CaseDisplayRow(id: UUID(), kind: .secret, displayName: longKey, description: longDescription, projectID: long.id)

        let candidates: [(String, AnyView)] = [
            ("general header", AnyView(IslandCaseProjectRow(section: general, isExpanded: true, isDropTargeted: false,
                                                            onToggle: {}, onEdit: {}, onDelete: {}))),
            ("long header", AnyView(IslandCaseProjectRow(section: long, isExpanded: false, isDropTargeted: true,
                                                         onToggle: {}, onEdit: {}, onDelete: {}))),
            ("secret row", AnyView(IslandCaseSecretRow(row: secretRow, onEdit: {}, onCopy: {}, onDelete: {}))),
            ("detected key", AnyView(IslandCaseSecretRow(row: secretRow, detectedInAIChat: true,
                                                        onEdit: {}, onCopy: {}, onDelete: {}))),
            ("short value row", AnyView(IslandCaseSecretRow(
                row: CaseDisplayRow(id: UUID(), kind: .secret, displayName: longKey, description: longDescription,
                                    projectID: long.id, valueNotMasked: true),
                onEdit: {}, onCopy: {}, onDelete: {}))),
            ("add key row", AnyView(IslandCaseAddKeyRow(projectName: longProject, action: {}))),
            ("delete confirmation", AnyView(IslandCaseProjectDeleteConfirmation(name: longProject, keyCount: 999,
                                                                               onConfirm: {}, onCancel: {}))),
        ]
        for (name, view) in candidates {
            XCTAssertLessThanOrEqual(measuredWidth(view, width: width), width, "\(name) overflows \(width) pt")
        }

        let payload = samplePayload(extraProjectName: longProject, extraKeyName: longKey)
        let fixture = try await PanelFixture(payload: payload, width: width)
        defer { fixture.close() }
        fixture.viewModel.expandedProjectIDs.insert(serversID)
        fixture.settle()
        XCTAssertLessThanOrEqual(measuredWidth(IslandCaseVaultPanel(viewModel: fixture.viewModel), width: width), width)
        try fixture.saveImage("case-panel-310-long")
        XCTAssertFalse(fixture.isWindowVisible)
    }

    // MARK: - Adding a key: "+ Key" is the first row of a project

    func test_extra_add_key_row_is_only_in_the_pinned_panel() throws {
        let source = try panelSources()
        let pin = try XCTUnwrap(source.range(of: "private func pinnedPanel"))
        let editor = try XCTUnwrap(source.range(of: "private func pinnedEditor"))
        XCTAssertTrue(source[pin.upperBound..<editor.lowerBound].contains("addKeyRow(section)"))
        XCTAssertEqual(source.components(separatedBy: "addKeyRow(section)").count - 1, 1)
    }

    func test_hundred_key_project_shows_add_key_and_the_saved_key_without_scrolling() async throws {
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120), width: 310,
                                             height: IslandCaseVaultStyle.panelHeight)
        defer { fixture.close() }
        let viewModel = fixture.viewModel
        viewModel.expandedProjectIDs = [serversID]
        fixture.settle()
        try fixture.saveImage("case-add-key-top-120")

        // A name that sorts last used to land a hundred rows below the form.
        try viewModel.submitName("ZZZ_LAST_KEY", projectID: serversID)
        XCTAssertNil(viewModel.lastAddedSecretID, "nothing is saved until the value is entered")
        try viewModel.submitValue("fixture-value")
        var section = try XCTUnwrap(viewModel.projectSections.first { $0.id == serversID })
        XCTAssertEqual(section.keyCount, 121)
        XCTAssertEqual(section.secrets.prefix(3).map(\.displayName), ["ZZZ_LAST_KEY", "KEY_000", "KEY_001"],
                       "the saved key is first, right under + Key; the rest stay by name")
        XCTAssertEqual(viewModel.lastAddedSecretID, section.secrets.first?.id)
        fixture.settle()
        try fixture.saveImage("case-add-key-saved-120")

        // The next saved key takes that place; the previous one returns to its place by name.
        try viewModel.submitName("MMM_MIDDLE_KEY", projectID: serversID)
        try viewModel.submitValue("fixture-value")
        section = try XCTUnwrap(viewModel.projectSections.first { $0.id == serversID })
        XCTAssertEqual(section.secrets.first?.displayName, "MMM_MIDDLE_KEY")
        XCTAssertEqual(section.secrets.last?.displayName, "ZZZ_LAST_KEY")
        XCTAssertEqual(section.secrets.dropFirst().map(\.displayName),
                       section.secrets.dropFirst().map(\.displayName)
                           .sorted { $0.localizedStandardCompare($1) == .orderedAscending })

        // Other projects keep their order, and the names an agent sees are unchanged.
        XCTAssertEqual(viewModel.projectSections[0].secrets.map(\.displayName), ["OPENAI_API_KEY", "OPENROUTER_API_KEY"])
        XCTAssertFalse(fixture.isWindowVisible)
    }

    func test_saved_key_returns_to_its_place_by_name_after_case_locks() async throws {
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120))
        defer { fixture.close() }
        let viewModel = fixture.viewModel
        try viewModel.submitName("ZZZ_LAST_KEY", projectID: serversID)
        try viewModel.submitValue("fixture-value")
        XCTAssertNotNil(viewModel.lastAddedSecretID)

        viewModel.lock()
        XCTAssertNil(viewModel.lastAddedSecretID)
        try await viewModel.unlock()
        let section = try XCTUnwrap(viewModel.projectSections.first { $0.id == serversID })
        XCTAssertEqual(section.secrets.first?.displayName, "KEY_000")
        XCTAssertEqual(section.secrets.last?.displayName, "ZZZ_LAST_KEY")
    }

    func test_editing_and_moving_keys_work_after_an_add() async throws {
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120))
        defer { fixture.close() }
        let viewModel = fixture.viewModel
        try viewModel.submitName("ZZZ_LAST_KEY", projectID: serversID)
        try viewModel.submitValue("fixture-value")
        let saved = try XCTUnwrap(viewModel.lastAddedSecretID)

        try viewModel.renameSecret(saved, rawName: "ZZZ_RENAMED")
        try viewModel.setSecretDescription(saved, "note")
        XCTAssertEqual(viewModel.projectSections.first { $0.id == serversID }?.secrets.first?.displayName, "ZZZ_RENAMED")

        // Dragging it to another project keeps it in view there too.
        try viewModel.moveSecret(saved, toProject: terraID)
        XCTAssertEqual(viewModel.projectSections.first { $0.id == terraID }?.secrets.map(\.displayName),
                       ["ZZZ_RENAMED", "POSTGRES_PASSWORD"])
        XCTAssertEqual(viewModel.projectSections.first { $0.id == serversID }?.secrets.first?.displayName, "KEY_000")

        try viewModel.deleteSecret(saved)
        XCTAssertEqual(viewModel.projectSections.first { $0.id == terraID }?.secrets.map(\.displayName), ["POSTGRES_PASSWORD"])
    }

    func test_empty_project_offers_add_key_and_shows_its_first_key() async throws {
        let emptyID = UUID()
        var payload = samplePayload()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        payload.projects.append(CaseProject(id: emptyID, name: "empty", description: "", createdAt: date, updatedAt: date))
        let fixture = try await PanelFixture(payload: payload, width: 310, height: IslandCaseVaultStyle.panelHeight)
        defer { fixture.close() }
        let viewModel = fixture.viewModel
        viewModel.expandedProjectIDs = [emptyID]
        fixture.settle()
        XCTAssertEqual(viewModel.projectSections.first { $0.id == emptyID }?.secrets, [])
        try fixture.saveImage("case-add-key-empty-project")

        try viewModel.submitName("FIRST_KEY", projectID: emptyID)
        try viewModel.submitValue("fixture-value")
        fixture.settle()
        let section = try XCTUnwrap(viewModel.projectSections.first { $0.id == emptyID })
        XCTAssertEqual(section.secrets.map(\.displayName), ["FIRST_KEY"])
        XCTAssertEqual(viewModel.lastAddedSecretID, section.secrets.first?.id)
        try fixture.saveImage("case-add-key-empty-project-saved")
        XCTAssertFalse(fixture.isWindowVisible)
    }

    func test_cancelled_add_saves_nothing_and_keeps_the_order() async throws {
        let fixture = try await PanelFixture(payload: bigProjectPayload(keyCount: 120), width: 310,
                                             height: IslandCaseVaultStyle.panelHeight)
        defer { fixture.close() }
        let viewModel = fixture.viewModel
        viewModel.expandedProjectIDs.insert(serversID)
        fixture.settle()
        let before = viewModel.projectSections

        try viewModel.submitName("ZZZ_NEVER_SAVED", projectID: serversID)
        viewModel.cancelInput()
        fixture.settle()

        XCTAssertEqual(viewModel.inputMode, .name)
        XCTAssertNil(viewModel.lastAddedSecretID)
        XCTAssertEqual(viewModel.projectSections, before)
        XCTAssertThrowsError(try viewModel.submitValue("fixture-value"), "a cancelled name cannot take a value")
        XCTAssertThrowsError(try viewModel.submitName("", projectID: serversID), "an empty name is refused")
        XCTAssertNil(viewModel.lastAddedSecretID)
        XCTAssertEqual(viewModel.projectSections, before)
    }

    func test_add_during_search_leaves_search_and_shows_the_saved_key_first() async throws {
        var payload = bigProjectPayload(keyCount: 119)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let stripe = secret("STRIPE_WEBHOOK", serversID, date)
        payload.secrets.append(stripe)
        payload.values.append(CaseSecretValue(secretID: stripe.id, value: "fixture"))
        let fixture = try await PanelFixture(payload: payload, width: 310, height: IslandCaseVaultStyle.panelHeight)
        defer { fixture.close() }
        let viewModel = fixture.viewModel

        // Key-only match: the project shows just the matching key, with + Key above it.
        viewModel.query = "stripe"
        fixture.settle()
        XCTAssertEqual(viewModel.projectSections.map(\.id), [serversID])
        XCTAssertEqual(viewModel.projectSections[0].secrets.map(\.displayName), ["STRIPE_WEBHOOK"])
        XCTAssertTrue(IslandCaseVaultPanel.isExpanded(viewModel.projectSections[0], expandedIDs: [], isSearching: true))
        try fixture.saveImage("case-add-key-search")

        // What + Key does in the panel: open the project, then leave search.
        viewModel.expandedProjectIDs = [serversID]
        viewModel.cancelInput()
        try viewModel.submitName("ZZZ_NOT_MATCHING_THE_QUERY", projectID: serversID)
        try viewModel.submitValue("fixture-value")
        fixture.settle()

        XCTAssertFalse(viewModel.isSearching)
        var section = try XCTUnwrap(viewModel.projectSections.first { $0.id == serversID })
        XCTAssertEqual(section.secrets.count, 121, "the full project is back, new key included")
        XCTAssertEqual(section.secrets.first?.displayName, "ZZZ_NOT_MATCHING_THE_QUERY")
        try fixture.saveImage("case-add-key-search-saved")

        // A value saved while a query is still typed also ends the search.
        viewModel.query = "stripe"
        try viewModel.submitName("YYY_ALSO_NOT_MATCHING", projectID: serversID)
        try viewModel.submitValue("fixture-value")
        XCTAssertFalse(viewModel.isSearching)
        section = try XCTUnwrap(viewModel.projectSections.first { $0.id == serversID })
        XCTAssertEqual(section.secrets.first?.displayName, "YYY_ALSO_NOT_MATCHING")

        // A later search still ranks by the query: matching keys first.
        viewModel.query = "stripe"
        XCTAssertEqual(viewModel.projectSections[0].secrets.map(\.displayName), ["STRIPE_WEBHOOK"])
        viewModel.query = "servers"
        XCTAssertEqual(viewModel.projectSections[0].secrets.first?.displayName, "YYY_ALSO_NOT_MATCHING",
                       "a project match lists every key, the saved one first")
    }

    func test_lock_forgets_the_last_added_key() async throws {
        let fixture = try await PanelFixture(payload: samplePayload())
        defer { fixture.close() }
        try fixture.viewModel.submitName("NEW_KEY")
        try fixture.viewModel.submitValue("fixture-value")
        XCTAssertNotNil(fixture.viewModel.lastAddedSecretID)
        fixture.viewModel.lock()
        XCTAssertNil(fixture.viewModel.lastAddedSecretID)
    }

    /// `servers` with `keyCount` keys named KEY_000…, plus General and terra-hiring.
    private func bigProjectPayload(keyCount: Int) -> CaseVaultPayload {
        var payload = samplePayload()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        payload.secrets.removeAll { $0.projectID == serversID }
        payload.secrets += (0..<keyCount).map { secret(String(format: "KEY_%03d", $0), serversID, date) }
        payload.values = payload.secrets.map { CaseSecretValue(secretID: $0.id, value: "fixture") }
        return payload
    }

    private func measuredWidth<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let controller = NSHostingController(rootView: view.environment(\.colorScheme, .dark))
        return controller.sizeThatFits(in: CGSize(width: width, height: 2_000)).width
    }

    // MARK: - Fixtures

    private func samplePayload(extraProjectName: String? = nil, extraKeyName: String? = nil) -> CaseVaultPayload {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var projects = [
            CaseProject.general(now: date),
            CaseProject(id: terraID, name: "terra-hiring", description: "", createdAt: date, updatedAt: date),
            CaseProject(id: serversID, name: "servers", description: "Netcup и VPN", createdAt: date, updatedAt: date),
        ]
        var secrets = [
            secret("OPENAI_API_KEY", CaseProject.generalID, date, description: "Личный ключ"),
            secret("OPENROUTER_API_KEY", CaseProject.generalID, date),
            secret("NETCUP_IP", serversID, date),
            secret("NETCUP_PASSWORD", serversID, date),
            secret("POSTGRES_PASSWORD", terraID, date),
        ]
        if let extraProjectName {
            projects.append(CaseProject(id: UUID(), name: extraProjectName, description: "", createdAt: date, updatedAt: date))
        }
        if let extraKeyName {
            secrets.append(secret(extraKeyName, serversID, date,
                                  description: String(repeating: "очень длинное описание ", count: 6)))
        }
        return CaseVaultPayload(
            projects: projects,
            secrets: secrets,
            values: secrets.map { CaseSecretValue(secretID: $0.id, value: "fixture") },
            apps: [CaseKnownClient.claudeCode, .codex].map {
                CaseAppRegistration(id: UUID(), displayName: $0.displayName, identity: $0.identity,
                                    defaultMode: .approve, projectModes: [:], createdAt: date)
            }
        )
    }

    private func secret(_ name: String, _ projectID: UUID, _ date: Date, description: String = "") -> CaseSecret {
        CaseSecret(id: UUID(), name: name, projectID: projectID, description: description,
                   copyCount: 0, lastCopiedAt: nil, createdAt: date, updatedAt: date)
    }

    private func panelSources() throws -> String {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            url.deleteLastPathComponent()
        }
        let directory = url.appendingPathComponent("Sources/Sidekey/DynamicIsland")
        return try ["IslandCaseVaultPanel.swift", "IslandCaseProjectRow.swift", "IslandCaseSecretRow.swift"]
            .map { name -> String in
                let file = directory.appendingPathComponent(name)
                return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            }
            .joined(separator: "\n")
    }
}

@MainActor
private final class PanelFixture {
    let viewModel: CaseViewModel
    let window: NSWindow
    let host: NSHostingView<AnyView>
    let bridge = IslandHoverHitBridge()
    let pasteboard = LayoutStubPasteboard()
    final class Band {
        var height: CGFloat = 0
        var expanded = false
        var presentation: EdgePresentation?
    }
    let band = Band()
    let service: CaseVaultService
    private let suite = "CasePinTest.\(UUID().uuidString)"

    init(payload: CaseVaultPayload, width: CGFloat = 310, height: CGFloat = 480,
         creation: IslandCaseVaultPanel.Creation? = nil, island: AppState? = nil, detectedIDs: [UUID] = [],
         clients: CaseClientConfiguring = FakeClientSetup(), edge: EdgeAnchor = .defaultPosition) async throws {
        _ = NSApplication.shared
        var sourceRoot = URL(fileURLWithPath: #filePath)
        while sourceRoot.path != "/", !FileManager.default.fileExists(atPath: sourceRoot.appendingPathComponent("Package.swift").path) {
            sourceRoot.deleteLastPathComponent()
        }
        ProviderBrandIconAsset.setResourceDirectoryForTesting(sourceRoot.appendingPathComponent("Resources/UsefulLinkIcons"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(detectedIDs.map(\.uuidString), forKey: CaseHistoryCheck.detectedIDsKey)
        service = CaseVaultService(store: LayoutStubStore(payload: payload), keyProvider: LayoutStubKeys(),
                                   historyCheck: CaseHistoryCheck(defaults: defaults))
        viewModel = CaseViewModel(
            service: service,
            authenticator: LayoutStubAuthenticator(),
            pasteboard: pasteboard,
            scheduleIdleLock: { _, _ in LayoutStubCancellable() }, clients: clients
        )
        try await viewModel.unlock()

        window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let modelForRendering = viewModel
        let content: AnyView
        if let island {
            let preferences = DisplayPreferences(defaults: defaults)
            preferences.hideIslandHoverWidgets = true
            // The narrow hosts exercise the panel at a range of synthetic
            // widths. Full-size hosts include both transparent margins.
            let fullHost = width >= IslandHoverPanelHitZone.hostWidth(compactWidth: 310)
            content = AnyView(IslandView(compactHeight: fullHost ? 38 : 32, compactWidth: fullHost ? 310 : width,
                                         edge: edge, onEdgeChange: { [band] in band.presentation = $0 }, appState: island,
                                         onHoverChange: { [band] in band.expanded = $0 },
                                         onKeyboardFocusRequest: { if $0 && island.casePin != nil { XCTFail("No focus grab on a pin") } },
                                         hoverHitBridge: bridge,
                                         onHoverPanelBandHeightChange: { [band] in band.height = $0 },
                                         displayPreferences: preferences,
                                         hoverLayout: HoverLayoutStore(defaults: defaults),
                                         caseModel: modelForRendering))
        } else {
            content = AnyView(IslandCaseVaultPanel(viewModel: modelForRendering, creation: creation))
        }
        host = NSHostingView(rootView: AnyView(
            content.frame(width: width, height: height, alignment: .topTrailing)
                .background(Color(white: 0.08))
                .environment(\.colorScheme, .dark)
        ))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.contentView = host
        settle()
    }

    var isWindowVisible: Bool { window.isVisible || window.isKeyWindow }

    func settle(_ seconds: TimeInterval = 0.15) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
        host.layoutSubtreeIfNeeded()
    }

    var fields: [NSTextField] {
        func find(_ node: NSView) -> [NSTextField] {
            (node as? NSTextField).map { [$0] } ?? node.subviews.flatMap(find)
        }
        return find(host).sorted { host.convert($0.bounds, from: $0).minY < host.convert($1.bounds, from: $1).minY }
    }

    func background(x: Int, y: Int) throws -> CGFloat {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = bitmap.pixelsWide / Int(host.bounds.width)
        return try XCTUnwrap(bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB)).redComponent
    }

    func brightestInk(in rect: CGRect) throws -> CGFloat {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        var peak: CGFloat = 0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                peak = max(peak, pixel.redComponent)
            }
        }
        return peak
    }

    /// The window guard keeps physical pointer events out. Deliver a synthetic
    /// enter/exit to each installed tracking area covering the requested point.
    func hover(_ entering: Bool, x: CGFloat, y: CGFloat, regions: Int) throws {
        let point = host.convert(NSPoint(x: x, y: y), to: nil)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited,
            location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
        func deliver(_ view: NSView) -> Int {
            if let target = view as? CaseHoverRegion.Target,
               target.visibleRect.contains(target.convert(point, from: nil)) {
                XCTAssertTrue(target.trackingAreas.contains { $0.options.contains(.activeAlways) && $0.owner === target })
                if entering { target.mouseEntered(with: event) } else { target.mouseExited(with: event) }
                return 1
            }
            return view.subviews.map(deliver).reduce(0, +)
        }
        XCTAssertEqual(deliver(host), regions)
        settle(0.18)
    }

    var deletionTarget: CaseProjectDeleteKeys.Target? {
        func find(_ view: NSView) -> CaseProjectDeleteKeys.Target? {
            if let target = view as? CaseProjectDeleteKeys.Target { return target }
            for child in view.subviews {
                if let target = find(child) { return target }
            }
            return nil
        }
        return find(host)
    }

    func shortcut(_ code: UInt16, flags: NSEvent.ModifierFlags = .option, repeatPress: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: repeatPress, keyCode: code))
    }

    /// Deliver only to the zero-opacity, off-display fixture. Never post a system event.
    func click(x: CGFloat, y: CGFloat) throws {
        try point(.leftMouseDown, x: x, y: y)
        try point(.leftMouseUp, x: x, y: y)
    }

    func point(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws {
        let point = host.convert(NSPoint(x: x, y: y), to: nil)
        window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        settle(0.10)
    }

    func type(_ text: String, in field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        settle(0.06)
    }

    func submit(_ field: NSTextField) throws {
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertNewline(nil)
        settle(0.1)
    }

    func saveImage(_ name: String, crop: CGRect? = nil) throws {
        guard let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var bounds = crop ?? host.bounds
        if crop == nil, band.height > 0 { bounds.size.height = min(bounds.height, 32 + band.height) }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent(name + ".png"))
    }

    func close() {
        window.contentView = nil
        window.close()
        UserDefaults().removePersistentDomain(forName: suite)
        ProviderBrandIconAsset.setResourceDirectoryForTesting(nil)
        ProviderBrandIconAsset.clearCacheForTesting()
    }
}

private final class LayoutStubStore: CaseVaultStoring {
    var payload: CaseVaultPayload
    init(payload: CaseVaultPayload) { self.payload = payload }
    func load(using key: SymmetricKey) throws -> CaseVaultPayload { payload }
    func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws { self.payload = payload }
    func reset() throws {}
}

private final class LayoutStubKeys: CaseVaultKeyProviding {
    func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
}

private struct LayoutStubAuthenticator: CaseAuthenticating {
    func authenticate(reason: String) async throws {}
}

private final class LayoutStubPasteboard: CasePasteboardWriting {
    private(set) var writes = 0
    func writeString(_ value: String) { writes += 1 }
}

private final class LayoutStubCancellable: CaseIdleLockCancellable {
    private(set) var isCancelled = false
    func cancel() { isCancelled = true }
}
