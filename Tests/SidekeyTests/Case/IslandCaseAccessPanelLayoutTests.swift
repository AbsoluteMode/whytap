import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Offscreen renders of the Case access screen. The window sits at -20 000 pt
/// and is never ordered front: no visible or key windows.
@MainActor
final class IslandCaseAccessPanelLayoutTests: XCTestCase {
    private let serversID = UUID()
    private let terraID = UUID()

    func test_access_panel_renders_registrations_at_310pt_without_overflow() async throws {
        let width: CGFloat = 310
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let claudeID = UUID()
        let cursorID = UUID()
        var payload = CaseVaultPayload(projects: [
            CaseProject.general(now: date),
            CaseProject(id: serversID, name: "servers", description: "", createdAt: date, updatedAt: date),
            CaseProject(id: terraID, name: "terra-hiring", description: "", createdAt: date, updatedAt: date),
        ])
        payload.apps = [
            CaseAppRegistration(id: claudeID, displayName: "Claude Code", identity: CaseKnownClient.claudeCode.identity,
                                defaultMode: .approve, projectModes: [serversID: .bypass], createdAt: date),
            CaseAppRegistration(id: UUID(), displayName: "Codex", identity: CaseKnownClient.codex.identity,
                                defaultMode: .approve, projectModes: [:], createdAt: date),
            CaseAppRegistration(id: UUID(), displayName: "OpenCode", identity: .builtInOpenCode,
                                defaultMode: .bypass, projectModes: [:], createdAt: date),
            CaseAppRegistration(id: cursorID, displayName: "Cursor", identity: CaseKnownClient.cursor.identity,
                                defaultMode: .bypass, projectModes: [:], createdAt: date),
        ]
        let granted = CaseSecret(id: UUID(), name: String(repeating: "W", count: 64), projectID: terraID,
                                 description: "", copyCount: 0, lastCopiedAt: nil, createdAt: date, updatedAt: date)
        payload.secrets = [granted]
        payload.values = [CaseSecretValue(secretID: granted.id, value: "fixture")]
        payload.apps[0].allowlistedKeys = [CaseKeyGrant(projectID: terraID, secretID: granted.id)]
        payload.apps[0].allowedProjectIDs = [serversID]
        payload.timedApprovalMinutes = 25

        let service = CaseVaultService(store: AccessStubStore(payload: payload), keyProvider: AccessStubKeys())
        let viewModel = CaseViewModel(service: service, authenticator: AccessStubAuthenticator(),
                                      pasteboard: AccessStubPasteboard(),
                                      scheduleIdleLock: { _, _ in AccessStubCancellable() },
                                      clients: FakeClientSetup())
        try await viewModel.unlock()

        let panel = IslandCaseAccessPanel(viewModel: viewModel, onBack: {}, appID: claudeID)
        XCTAssertLessThanOrEqual(measuredWidth(panel, width: width), width)

        // Hint only for the shared-terminal editor in Bypass.
        XCTAssertTrue(IslandCaseAccessPanel.showsSharedTerminalHint(app: payload.apps[3], known: .cursor))
        XCTAssertFalse(IslandCaseAccessPanel.showsSharedTerminalHint(app: payload.apps[0], known: .claudeCode))
        var cursorApprove = payload.apps[3]
        cursorApprove.defaultMode = .approve
        XCTAssertFalse(IslandCaseAccessPanel.showsSharedTerminalHint(app: cursorApprove, known: .cursor))
        cursorApprove.projectModes[serversID] = .bypass
        XCTAssertTrue(IslandCaseAccessPanel.showsSharedTerminalHint(app: cursorApprove, known: .cursor))
        let custom = CaseAppRegistration(id: UUID(), displayName: "Zed", identity: .executablePath("/Applications/Zed.app"),
                                         defaultMode: .bypass, projectModes: [:], createdAt: date)
        XCTAssertTrue(IslandCaseAccessPanel.showsSharedTerminalHint(app: custom, known: nil))

        try withBrandAssets {
            for width in [CGFloat(310), CGFloat(390)] {
                for (name, appID) in [("selected", claudeID as UUID?), ("all", payload.apps[1].id as UUID?), ("bypass", cursorID as UUID?), ("connect", nil)] {
                    try renderPanel(IslandCaseAccessPanel(viewModel: viewModel, onBack: {}, appID: appID),
                                    width: width, name: "case-access-\(name)-\(Int(width))")
                }
            }
        }
    }

    func test_allow_picker_across_projects_shows_exact_recipients_and_saves_once_unlocked() async throws {
        let now = Date()
        let projects = [CaseProject.general(now: now),
                        CaseProject(id: serversID, name: "Analytics", description: "", createdAt: now, updatedAt: now),
                        CaseProject(id: terraID, name: "Reports", description: "", createdAt: now, updatedAt: now)]
        var data = CaseVaultPayload(projects: projects)
        data.apps = [CaseKnownClient.codex, .claudeCode, .cursor, .builtInOpenCode].map { client in
            CaseAppRegistration(id: UUID(), displayName: client.displayName, identity: client.identity,
                                defaultMode: .approve, projectModes: [:], createdAt: now)
        }
        let names = ["API_TOKEN", "REGION", "DATABASE_URL", "REPORT_TOKEN", String(repeating: "W", count: 64)]
        for (i, name) in names.enumerated() {
            let item = CaseSecret(id: UUID(), name: name, projectID: i < 2 ? serversID : terraID, description: "",
                                  copyCount: 0, lastCopiedAt: nil, createdAt: now, updatedAt: now)
            data.secrets.append(item)
            data.values.append(CaseSecretValue(secretID: item.id, value: "placeholder"))
        }
        let store = AccessStubStore(payload: data)
        let service = CaseVaultService(store: store, keyProvider: AccessStubKeys())
        let model = CaseViewModel(service: service, authenticator: AccessStubAuthenticator(),
                                  pasteboard: AccessStubPasteboard(), scheduleIdleLock: { _, _ in AccessStubCancellable() },
                                  clients: FakeClientSetup())
        try await model.unlock()
        let revision = model.allowlistRevision
        model.query = "API_TOKEN"
        var selection = CaseBypassDraft()
        XCTAssertFalse(selection.canSave)
        for app in data.apps.prefix(2) { selection.toggleAgent(app.id) }
        XCTAssertFalse(selection.canSave)
        let chosen = [data.secrets[0], data.secrets[3]].map { CaseKeyGrant(projectID: $0.projectID, secretID: $0.id) }
        selection.toggle(chosen[0])
        selection.query = "Reports"
        XCTAssertEqual(selection.sections(in: model.allowlistSections, pinned: nil).map(\.id), [terraID])
        selection.toggle(chosen[1])
        selection.query = ""
        selection.selectedOnly = true
        XCTAssertTrue(selection.canSave)
        XCTAssertEqual(selection.sections(in: model.allowlistSections, pinned: nil).flatMap(\.secrets).map(\.displayName),
                       ["API_TOKEN", "REPORT_TOKEN"])
        try withBrandAssets {
            for width in [CGFloat(276), 324] {
                for (state, draft) in [("selected", selection), ("empty", CaseBypassDraft())] {
                    let panel = IslandCaseAllowPanel(viewModel: model, projectID: nil, onBack: {}, onSaved: {}, draft: draft)
                    try renderPanel(panel, width: width, name: "case-allow-\(state)-\(Int(width))")
                }
                try renderPanel(IslandCaseConnectedApps(registrations: data.apps, onOpenAccess: { _ in },
                                                        onConnect: {}, onAllow: {}).padding(.horizontal, 10),
                                width: width, name: "case-allow-toolbar-\(Int(width))", height: 44)
            }
        }
        XCTAssertEqual(store.payload, data)
        try model.allowBypass(keys: selection.keys, agents: selection.agents, revision: revision)
        for app in store.payload.apps {
            XCTAssertEqual(app.allowlistedKeys ?? [], selection.agents.contains(app.id) ? selection.keys : [])
        }
        XCTAssertEqual(model.query, "API_TOKEN")
        XCTAssertThrowsError(try model.allowBypass(keys: selection.keys, agents: selection.agents, revision: revision))
        selection.toggle(chosen[0])
        selection.toggle(chosen[1])
        XCTAssertFalse(selection.selectedOnly)
        XCTAssertFalse(selection.canSave)
        model.lock()
        XCTAssertTrue(model.allowlistSections.isEmpty)
        XCTAssertThrowsError(try model.allowBypass(keys: Set(chosen), agents: selection.agents, revision: model.allowlistRevision))
    }

    func test_allow_picker_shows_saved_agents_independent_of_search_and_draft() async throws {
        let now = Date()
        var data = CaseVaultPayload(projects: [
            CaseProject.general(now: now),
            CaseProject(id: serversID, name: "Analytics", description: "", createdAt: now, updatedAt: now),
            CaseProject(id: terraID, name: "Reports", description: "", createdAt: now, updatedAt: now)
        ])
        data.apps = [CaseKnownClient.claudeCode, .codex, .builtInOpenCode].map { client in
            CaseAppRegistration(id: UUID(), displayName: client.displayName, identity: client.identity,
                                defaultMode: .approve, projectModes: [:], createdAt: now)
        }
        let names = ["API_TOKEN", "DATABASE_URL", "REGION", "API_TOKEN", String(repeating: "W", count: 64)]
        data.secrets = names.enumerated().map { index, name in
            CaseSecret(id: UUID(), name: name, projectID: index < 3 ? serversID : terraID, description: "",
                       copyCount: 0, lastCopiedAt: nil, createdAt: now, updatedAt: now)
        }
        data.values = data.secrets.map { CaseSecretValue(secretID: $0.id, value: "fixture") }
        let keys = data.secrets.map { CaseKeyGrant(projectID: $0.projectID, secretID: $0.id) }
        data.apps[0].allowlistedKeys = [keys[0], keys[1], keys[4]]
        data.apps[1].allowlistedKeys = [keys[1], keys[4]]
        data.apps[2].allowlistedKeys = [keys[3], keys[4]]
        data.apps[2].projectModes[serversID] = .bypass
        let store = AccessStubStore(payload: data)
        let service = CaseVaultService(store: store, keyProvider: AccessStubKeys())
        let model = CaseViewModel(service: service, authenticator: AccessStubAuthenticator(),
                                  pasteboard: AccessStubPasteboard(), scheduleIdleLock: { _, _ in AccessStubCancellable() },
                                  clients: FakeClientSetup())
        try await model.unlock()
        var draft = CaseBypassDraft()
        draft.toggleAgent(data.apps[1].id)
        draft.toggle(keys[0])
        XCTAssertEqual(model.agentsWithKeyBypass(for: keys[0]), [data.apps[0]])
        XCTAssertEqual(model.agentsWithKeyBypass(for: keys[1]), [data.apps[0], data.apps[1]])
        XCTAssertTrue(model.agentsWithKeyBypass(for: keys[2]).isEmpty)
        XCTAssertEqual(model.agentsWithKeyBypass(for: keys[3]), [data.apps[2]])
        XCTAssertTrue(model.agentsWithKeyBypass(for: .init(projectID: terraID, secretID: keys[0].secretID)).isEmpty)
        draft.query = "api"
        let matches = draft.sections(in: model.allowlistSections, pinned: nil).flatMap(\.secrets)
        XCTAssertEqual(matches.map(\.id), [keys[0].secretID, keys[3].secretID])
        func render(_ name: String, query: String, width: CGFloat = 310) throws {
            var selection = draft
            selection.query = query
            let panel = IslandCaseAllowPanel(viewModel: model, projectID: nil, onBack: {}, onSaved: {}, draft: selection)
            try renderPanel(panel, width: width, name: "case-allow-grants-\(name)")
        }
        try withBrandAssets {
            try render("overview", query: "Analytics")
            try render("search", query: "api")
            try render("long", query: "WW", width: 276)
        }
        XCTAssertEqual(store.payload, data)
        try await model.setAccess(for: data.apps[0].id, mode: .approve, projects: nil, projectModes: [:],
                                  removingKeys: [keys[0], keys[1]])
        XCTAssertTrue(model.agentsWithKeyBypass(for: keys[0]).isEmpty)
        XCTAssertEqual(model.agentsWithKeyBypass(for: keys[1]), [data.apps[1]])
        XCTAssertEqual(model.agentsWithKeyBypass(for: keys[3]), [data.apps[2]])
        draft = CaseBypassDraft()
        try withBrandAssets { try render("revoked", query: "Analytics") }
        model.lock()
        XCTAssertTrue(model.agentsWithKeyBypass(for: keys[1]).isEmpty)
    }

    private func renderPanel<V: View>(_ panel: V, width: CGFloat, name: String,
                                      height: CGFloat = IslandCaseVaultStyle.panelHeight) throws {
        XCTAssertLessThanOrEqual(measuredWidth(panel, width: width), width)
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(panel.frame(width: width, height: height)
            .background(Color(white: 0.08)).environment(\.colorScheme, .dark)))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        host.layoutSubtreeIfNeeded()
        if let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: directory.appendingPathComponent(name + ".png"))
        }
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    func test_picker_ready_and_empty_states_fit_the_native_viewport() throws {
        try withBrandAssets {
            for width in [CGFloat(310), CGFloat(390)] {
                for (name, clients, loading, connected) in [
                    ("all", CaseKnownClient.connectableClients, false, false),
                    ("cursor", [.cursor], false, false),
                    ("opencode", [.builtInOpenCode], false, false),
                    ("claude-code", [.claudeCode], false, false),
                    ("codex", [.codex], false, false),
                    ("empty", [], false, false),
                    ("connected", [], false, true),
                    ("loading", [], true, false),
                ] {
                    try renderPanel(IslandCaseClientPicker(clients: clients, isLoading: loading,
                                                          hasConnectedClients: connected, onChoose: { _ in })
                        .padding(10), width: width, name: "case-picker-\(name)-\(Int(width))")
                }
            }
        }
    }

    func test_project_search_matches_metadata_terms_and_preserves_order() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let projects = [
            CaseProject.general(now: date),
            CaseProject(id: serversID, name: "Серверы Café", description: "Production Europe", createdAt: date, updatedAt: date),
            CaseProject(id: terraID, name: "terra-hiring", description: "Тестовый стенд", createdAt: date, updatedAt: date),
        ]
        XCTAssertEqual(CaseAccessProjectPicker.filteredProjects(projects, query: " \n "), projects)
        XCTAssertEqual(CaseAccessProjectPicker.filteredProjects(projects, query: "CAFE серверы").map(\.id), [serversID])
        XCTAssertEqual(CaseAccessProjectPicker.filteredProjects(projects, query: "europe prod").map(\.id), [serversID])
        XCTAssertEqual(CaseAccessProjectPicker.filteredProjects(projects, query: "ТЕСТОВЫЙ").map(\.id), [terraID])
        XCTAssertEqual(CaseAccessProjectPicker.filteredProjects(projects, query: "general").map(\.id), [CaseProject.generalID])
        XCTAssertTrue(CaseAccessProjectPicker.filteredProjects(projects, query: "missing").isEmpty)
        XCTAssertTrue(CaseAccessProjectPicker.filteredProjects(projects, query: "cafe hiring").isEmpty)
    }

    func test_project_search_results_and_empty_state_fit_the_native_viewport() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let projects = [
            CaseProject.general(now: date),
            CaseProject(id: serversID, name: "Очень длинное название проекта — production Europe", description: "Серверы", createdAt: date, updatedAt: date),
            CaseProject(id: terraID, name: "terra-hiring", description: "", createdAt: date, updatedAt: date),
        ]
        for width in [CGFloat(310), CGFloat(390)] {
            for (name, query, enabled) in [("all", "", true), ("match", "серверы", true),
                                            ("empty", "missing", true), ("disabled", "серверы", false)] {
                try renderPanel(ScrollView {
                    CaseAccessProjectPicker(projects: projects, query: .constant(query),
                                            selection: .constant([serversID, terraID]))
                        .disabled(!enabled).padding(20)
                }, width: width, name: "case-scope-search-\(name)-\(Int(width))")
            }
        }
    }

    func test_native_search_edit_keeps_the_full_project_selection() async throws {
        _ = NSApplication.shared
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let projects = [
            CaseProject(id: serversID, name: "servers", description: "", createdAt: date, updatedAt: date),
            CaseProject(id: terraID, name: "terra-hiring", description: "", createdAt: date, updatedAt: date),
        ]
        var query = ""
        var selection: Set<UUID> = [serversID, terraID]
        var scopeWrites = 0
        let picker = CaseAccessProjectPicker(projects: projects,
                                             query: Binding(get: { query }, set: { query = $0 }),
                                             selection: Binding(get: { selection }, set: {
                                                 selection = $0
                                                 scopeWrites += 1
                                             }))
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 310, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: picker)
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(host).first)
        for text in ["servers", "missing", ""] {
            field.stringValue = text
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            XCTAssertEqual(query, text)
            XCTAssertEqual(selection, [serversID, terraID], "Hidden projects must stay selected")
        }
        XCTAssertEqual(scopeWrites, 0, "Search must not edit access rights")
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }

    func test_whytap_mark_is_a_hollow_white_ring_with_a_two_point_stroke() throws {
        let renderer = ImageRenderer(content: CaseAppBrandIcon(identity: .builtInOpenCode, size: 18))
        renderer.scale = 2
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        XCTAssertEqual(image.pixelsWide, 36)
        XCTAssertEqual(image.pixelsHigh, 36)
        guard image.pixelsWide == 36, image.pixelsHigh == 36 else { return }
        for y in 0..<36 {
            for x in 0..<36 {
                let radius = hypot(Double(x) - 17.5, Double(y) - 17.5)
                let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                if radius < 13.25 || radius > 18.75 {
                    XCTAssertLessThan(pixel.alphaComponent, 0.02)
                } else if radius > 14.75 && radius < 17.25 {
                    XCTAssertGreaterThan(min(pixel.redComponent, pixel.greenComponent,
                                             pixel.blueComponent, pixel.alphaComponent), 0.96)
                }
            }
        }
        let diameter = try (0..<36).map { try XCTUnwrap(image.colorAt(x: $0, y: 18)).alphaComponent }
        XCTAssertEqual(diameter.filter { $0 > 0.5 }.count, 8)
        XCTAssertGreaterThan(diameter[0], 0.9)
        XCTAssertGreaterThan(diameter[35], 0.9)
    }

    func test_connected_agents_and_whytap_ring_interaction_states() throws {
        try withBrandAssets {
            let clients: [CaseKnownClient] = [.claudeCode, .codex, .builtInOpenCode]
            let registrations = clients.map {
                CaseAppRegistration(id: UUID(), displayName: $0.displayName, identity: $0.identity,
                                    defaultMode: .approve, projectModes: [:], createdAt: Date(timeIntervalSince1970: 0))
            }
            let strip = IslandCaseConnectedApps(registrations: registrations, onOpenAccess: { _ in }, onConnect: {})
                .padding(.top, 6)
                .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.10)).frame(height: 0.5) }
                .padding(.horizontal, 10)
                .padding(.top, 10)
            try renderPanel(strip, width: 310, name: "case-connected-agents", height: 64)

            let agent = try XCTUnwrap(registrations.last)
            let states = [(false, false, false, true), (true, false, false, true),
                          (true, true, false, true), (false, false, true, true), (true, true, true, false)]
            let icons = HStack(spacing: 20) {
                ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                    let (hover, press, focus, enabled) = state
                    CaseConnectedAppIcon(app: agent, isHighlighted: enabled && (hover || focus),
                                         isFocused: enabled && focus)
                        .environment(\.caseButtonFeedback,
                                     CaseButtonFeedback(hovering: hover, pressed: press, focused: focus, enabled: enabled))
                        .opacity(enabled ? 1 : 0.4)
                }
            }
            try renderPanel(icons, width: 310, name: "case-ring-states", height: 64)
        }
    }

    func test_client_highlights_render_in_provider_colors() throws {
        try withBrandAssets {
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let clients: [CaseKnownClient] = [.builtInOpenCode, .cursor, .codex, .claudeCode]
            let row = HStack(spacing: 30) {
                ForEach(clients, id: \.self) { client in
                    let app = CaseAppRegistration(id: UUID(), displayName: client.displayName, identity: client.identity,
                                                  defaultMode: .approve, projectModes: [:], createdAt: date)
                    VStack(spacing: 8) {
                        CaseConnectedAppIcon(app: app, isHighlighted: true, isFocused: true)
                        Text(client.displayName).font(.system(size: 10)).foregroundStyle(.white)
                    }
                }
            }
            .padding(20)
            try renderPanel(row, width: 310, name: "case-provider-highlights")
        }
    }

    func test_interaction_feedback_states_render_without_geometry_changes() throws {
        let states = [("normal", false, false, false, true), ("hover", true, false, false, true),
                      ("pressed", true, true, false, true), ("focus", false, false, true, true),
                      ("disabled", true, true, true, false)]
        let panel = VStack(spacing: 8) {
            ForEach(Array(states.enumerated()), id: \.offset) { _, state in
                CaseAllowedKeyLabel(name: state.0, removed: false)
                    .foregroundStyle(.white.opacity(0.92))
                    .environment(\.caseButtonFeedback,
                                 CaseButtonFeedback(hovering: state.1, pressed: state.2, focused: state.3, enabled: state.4))
                    .opacity(state.4 ? 1 : 0.4)
            }
        }.padding(12)
        try renderPanel(panel, width: 310, name: "case-interaction-states-310")
    }

    func test_allowed_key_changes_only_the_action_in_each_state() throws {
        for removed in [false, true] {
            var marks: [Double] = []
            for state in [CaseButtonFeedback.idle, .hover, .pressed, .focus] {
                let row = CaseAllowedKeyLabel(name: "REPORT_TOKEN", removed: removed)
                    .frame(width: 266)
                    .foregroundStyle(.white.opacity(0.92))
                    .environment(\.caseButtonFeedback, state)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: row)
                renderer.scale = 2
                let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                XCTAssertEqual([pixels.pixelsWide, pixels.pixelsHigh], [532, 52])
                var mark = 0.0
                for y in 0..<pixels.pixelsHigh {
                    // Nothing should paint the gap between the name and action.
                    XCTAssertEqual(try XCTUnwrap(pixels.colorAt(x: 350, y: y)).alphaComponent, 0)
                    for x in 400..<pixels.pixelsWide {
                        mark += Double(try XCTUnwrap(pixels.colorAt(x: x, y: y)).alphaComponent)
                    }
                }
                marks.append(mark)
            }
            XCTAssertGreaterThan(marks[1], marks[0])
            XCTAssertLessThan(marks[2], marks[0])
            XCTAssertGreaterThan(marks[3], marks[1])
        }
        XCTAssertEqual(CaseButtonFeedback(hovering: true, pressed: true, focused: true, enabled: false), .disabled)
        XCTAssertEqual(CaseButtonFeedback(hovering: true, pressed: true, focused: true, enabled: true), .pressed)
        XCTAssertEqual(CaseButtonFeedback(hovering: false, pressed: false, focused: true, enabled: true), .focus)
    }

    func test_error_messages_are_user_facing() {
        XCTAssertEqual(IslandCaseAccessPanel.message(for: CaseViewModelError.authenticationFailed),
                       "Touch ID not confirmed — nothing changed")
        XCTAssertEqual(IslandCaseAccessPanel.message(for: CaseViewModelError.invalidMinutes), "Use 1 to 240 minutes")
    }

    private func measuredWidth<V: View>(_ view: V, width: CGFloat) -> CGFloat {
        let controller = NSHostingController(rootView: view.environment(\.colorScheme, .dark))
        return controller.sizeThatFits(in: CGSize(width: width, height: 2_000)).width
    }
}

private final class AccessStubStore: CaseVaultStoring {
    var payload: CaseVaultPayload
    init(payload: CaseVaultPayload) { self.payload = payload }
    func load(using key: SymmetricKey) throws -> CaseVaultPayload { payload }
    func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws { self.payload = payload }
    func reset() throws {}
}

private final class AccessStubKeys: CaseVaultKeyProviding {
    func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
}

private struct AccessStubAuthenticator: CaseAuthenticating {
    func authenticate(reason: String) async throws {}
}

private final class AccessStubPasteboard: CasePasteboardWriting {
    func writeString(_ value: String) {}
}

private final class AccessStubCancellable: CaseIdleLockCancellable {
    private(set) var isCancelled = false
    func cancel() { isCancelled = true }
}
