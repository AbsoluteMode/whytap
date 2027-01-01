import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class AgentPanelNavigationTests: XCTestCase {
    func testOnlyExplicitNativeRequestsSkipSelectionAndShowAnExistingDestination() throws {
        let commands: [(String, AgentPanelTarget)] = [
            ("Открой Edge.", .edge), ("Please open the Whytap Case panel", .drawer(.caseVault)),
            ("Покажи мне историю буфера обмена", .drawer(.history)), ("Open Tasks", .drawer(.tasks)),
            ("Покажи панель задач", .drawer(.tasks)), ("Открой яркость", .drawer(.brightness)),
            ("Open Display in Whytap", .drawer(.brightness)), ("Открой настройки", .settings(.features)),
            ("Open features", .settings(.features)), ("Open Keys & models", .settings(.apiAndModels)),
            ("Открой настройки агента", .settings(.agentMode)), ("Open hotkeys", .settings(.hotkeys)),
            ("Покажи разрешения", .settings(.permissions)), ("Open general settings", .settings(.other))
        ]
        for (input, target) in commands {
            let query = try XCTUnwrap(AgentShortcuts(showPanel: input))
            XCTAssertFalse(query.needsSelection)
            guard case .panel(let request) = query.route(selection: "Open Case") else { return XCTFail(input) }
            XCTAssertEqual(AgentPanelTarget(request.destination), target, input)
            XCTAssertEqual(AgentShortcuts(input).route(selection: nil), .harness(input))
        }
        for input in ["Не открывай Case", "Как открыть настройки?", "Show tasks", "Покажи горячие клавиши",
                      "Покажи ключи в Case", "Show Case projects", "Открой Case и добавь ключ",
                      "Open History and paste", "Open Display 90%", "Open Shot", "Open Record", "Open Quit",
                      "Open https://example.org", "Open Case\nOpen Tasks", "User request:\nOpen Case", "\"Open Case\"",
                      "Open Case?", "Open Case; open /Applications", "Открой системные настройки"] {
            XCTAssertNil(AgentPanelRequest(input), input)
            XCTAssertNil(AgentShortcuts(showPanel: input))
        }
    }

    func testPanelsYieldToPendingDecisionsAndActiveEditors() {
        let state = AppState()
        XCTAssertFalse(AgentPanelTarget.canOpen(in: state))
        state.agentPhase = .executing
        XCTAssertTrue(AgentPanelTarget.canOpen(in: state))
        let blockers: [ReferenceWritableKeyPath<AppState, Bool>] = [
            \.agentApprovalActive, \.caseApprovalActive, \.caseCardAttached, \.caseEditorBusy,
            \.hotkeyRecordingActive, \.screenshotActive, \.screenshotPreparing, \.calendarConnectionActive,
            \.layoutSwitchCardAttached, \.meetingSuggestionActive
        ]
        for blocker in blockers {
            state[keyPath: blocker] = true
            XCTAssertFalse(AgentPanelTarget.canOpen(in: state))
            state[keyPath: blocker] = false
        }
        state.phase = .recording
        XCTAssertFalse(AgentPanelTarget.canOpen(in: state))
        state.phase = .idle
        state.casePin = IslandCasePin(projectID: UUID())
        XCTAssertFalse(AgentPanelTarget.canOpen(in: state))
    }

    func testWorkspaceUsesTheSameDestinationsAndOnlySucceedsAfterPresentation() async throws {
        for panel: HoverInlinePanel in [.history, .tasks, .brightness, .caseVault] {
            XCTAssertEqual(AgentPanelTarget(workspace: .panel(panel)), .drawer(panel))
        }
        XCTAssertEqual(AgentPanelTarget(workspace: .feature(.agent)), .settings(.agentMode))
        XCTAssertEqual(AgentPanelTarget(workspace: .settings(.features)), .settings(.features))
        XCTAssertNil(AgentPanelTarget(workspace: .panel(.vocabularyEditor)))
        XCTAssertNil(AgentWorkCommand.named("whytap_show_panel"))

        let store = AgentWorkspace(ports: .init())
        let turn = try AgentFixture.begin(store)
        var opened = 0
        let actions = AgentFeatureActions(open: { owner, destination in
            XCTAssertTrue(owner === turn)
            XCTAssertEqual(AgentPanelTarget(workspace: destination), .drawer(.tasks))
            opened += 1
            if opened == 1 { throw AgentWorkError.busy }
            store.clear()
        })
        for expected in [AgentWorkError.busy, .cancelled, .cancelled] {
            do {
                _ = try await actions.perform(turn, .show, ["tool": .string(HoverTool.tasks.rawValue)])
                XCTFail("A rejected or superseded presentation cannot be reported as performed")
            } catch let error as AgentWorkError {
                XCTAssertEqual(error, expected)
            }
        }
        XCTAssertEqual(opened, 2)
    }

    func testNativeTurnUsesPolicyAndOnlyReportsTheUIResult() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let routing = AIRoutingStore(defaults: defaults)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        try keys.save("fixture", account: XCTUnwrap(ProviderAccount.openRouter.keychainAccount(in: routing)))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        StubURLProtocol.reset()
        defer { session.invalidateAndCancel(); StubURLProtocol.reset() }
        var targets: [AgentPanelRequest.Destination] = []
        var response = AgentPanelRequest.Outcome.shown
        let handler: NativeAgentAppControl.Handler = { _ in
            XCTFail("Navigation must not request any data or run an operation")
            return .failure("unexpected", "Unexpected")
        }
        var registered = true
        let provider = NativeAgentProvider(keys: keys, http: NativeAgentHTTP(session: session), routing: routing,
            workspace: { FileManager.default.temporaryDirectory.appendingPathComponent(suite) },
            showPanel: { targets.append($0); return response },
            appControl: { registered ? handler : nil },
            sources: { XCTFail("No source discovery"); return nil },
            usageSink: { _ in XCTFail("No model usage") }, diagnosticsSink: { _ in })
        var options = AgentRunOptions(model: "fixture")
        options.panelRequest = try XCTUnwrap(AgentPanelRequest("Open Case"))
        func check(_ reply: AgentSSEEvent) async {
            var events: [AgentSSEEvent] = []
            for await event in provider.run(prompt: "", resumeSessionID: nil, options: options) {
                events.append(event)
                if case .permissionRequest(let id, _, _, _) = event {
                    provider.respondToPermission(requestId: id, decision: .deny(message: "No"))
                }
            }
            XCTAssertEqual(events, [reply, .done(sources: [])])
            XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
        }
        XCTAssertNil(NativeAgentAppControl.tool(named: "whytap_show_panel"))
        await check(.actionCompleted)
        response = .busy
        await check(.finalAnswer(text: "Whytap is busy."))
        response = .unconfirmed
        await check(.finalAnswer(text: "Couldn’t confirm the panel opened."))
        options.bypassMode = true
        options.allowActions = false
        await check(.finalAnswer(text: "Action declined or disabled."))
        options.allowActions = true
        options.onlyTools = []
        await check(.finalAnswer(text: "Action declined or disabled."))
        options.onlyTools = nil
        options.codexReadOnly = .init(chosen: [], off: [])
        await check(.finalAnswer(text: "Action declined or disabled."))
        options.codexReadOnly = nil
        registered = false
        await check(.finalAnswer(text: "Panel unavailable."))
        XCTAssertEqual(targets, [.caseVault, .caseVault, .caseVault])
    }

    func testRepeatedEdgeShowPreservesSearchAndNeverRunsATool() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(), dropProviderBrand: { nil },
                                        agentProviderBrand: { nil })
        let panel = EdgeFanPanel(flow: flow, store: HoverLayoutStore(defaults: defaults), appState: state)
        defer { panel.hideFan(); panel.close() }
        panel.onAction = { _ in XCTFail("Show must never activate a tool") }
        let edge = EdgeAnchor(side: .right, fraction: 0.47)
        let area = CGRect(x: -30000, y: -30000, width: 1440, height: 900)
        var status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false)
        panel.present(anchor: edge, visible: area, status: status)
        XCTAssertTrue(panel.showSearchForAgent())
        let id = try XCTUnwrap(panel.currentSearch?.id)
        XCTAssertTrue(panel.showSearchForAgent())
        XCTAssertEqual(panel.currentSearch?.id, id)
        panel.openFromShortcut()
        XCTAssertFalse(panel.isExpanded)
        status.hasRequest = true
        panel.present(anchor: edge, visible: area, status: status)
        XCTAssertFalse(panel.showSearchForAgent())
        XCTAssertNil(panel.currentSearch)
    }
}
