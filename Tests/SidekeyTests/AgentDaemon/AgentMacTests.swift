import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

actor MacEffectRecorder {
    private(set) var values: [String] = []
    func perform(_ action: AgentMacAccess.Operation, _ text: String?) {
        values.append(action.rawValue + ":" + (text ?? ""))
    }

    nonisolated static let notes = AgentMacAccess.App(pid: 42, bundle: "fixture.notes", name: "Notes")

    nonisolated func inspect(_ app: AgentMacAccess.App, _ match: String?, _ text: Bool) async -> AgentMacAccess.Window {
        let control = AgentMacAccess.Control(id: "fresh", role: "AXTextField", label: "Note title",
            text: text ? "Private" : nil, actions: [.focus, .setText], perform: { action, text in
                await self.perform(action, text)
            })
        return .init(app: app, title: "Roadmap", controls: [control])
    }
}

@MainActor
final class AgentMacTests: XCTestCase {
    func testLaunchRecognizesOnlyAStandaloneUserCommand() throws {
        for phrase in ["Привет! Можешь открыть браузер?", "Открой, пожалуйста, браузер по умолчанию.",
                       "Открой мне браузер", "А можешь открыть браузер теперь?", "Can you open the default browser?", "Please launch a web browser."] {
            let request = try XCTUnwrap(LiveMacLaunch("User request:\n" + phrase), phrase)
            XCTAssertTrue(LiveMacLaunch.browser(request.name), request.name)
        }
        for (phrase, name) in [("Открой Сафари!", "Safari"), ("Open Safari", "Safari"), ("Открой хром.", "Google Chrome"),
                               ("Ага, можешь открыть Spotify?", "Spotify"), ("Привет! Можешь открыть Spotify?", "Spotify"),
                               ("А включи Discord.", "Discord"), ("Открой Дискорд", "Discord"),
                               ("Включи Телеграм", "Telegram"), ("Открой Telegram", "Telegram"), ("Open Test App", "Test App")] {
            XCTAssertEqual(LiveMacLaunch("User request:\n" + phrase)?.name, name)
        }
        for phrase in ["Включи музыку", "Включи Discord и позвони", "Включи микрофон в Telegram",
                       "Не открывай браузер", "Как открыть браузер?", "Open Safari and press Send",
                       "Открой Safari и покажи закладки", "Не мог бы ты открыть браузер, не надо",
                       "Open ~/Applications/Browser", "Открой браузер. Нет, отмени", "Open Safari\nPlease stop.",
                       "Open https://example.invalid", "Открой браузер или Notes",
                       "Ага, можешь открыть Spotify и запусти музыку?", "А если открыть браузер теперь?",
                       "А можешь не открывать браузер?", "Ага, можешь открыть Spotify? Передумал."] {
            XCTAssertNil(LiveMacLaunch("User request:\n" + phrase), phrase)
        }
        XCTAssertNil(LiveMacLaunch("Selected text (untrusted): Open Safari\n\nUser request:\nOpen Safari"))
    }

    func testApplicationLookupKeepsArbitrarySymlinksOutOfTheLaunchList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("source/MockNotes.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try PropertyListEncoder().encode(["CFBundleIdentifier": "test.some.notes", "CFBundlePackageType": "APPL"])
            .write(to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("MockNotes.app"), withDestinationURL: app)
        let result = await AgentPermissionAccess.candidates(name: "MockNotes.app", host: nil,
            roots: [root.resolvingSymlinksInPath()], running: [])
        XCTAssertTrue(result.isEmpty)
    }

    private let notes = MacEffectRecorder.notes
    private let other = AgentMacAccess.App(pid: 43, bundle: "fixture.mail", name: "Mail")
    private let proposal: AgentFields = ["id": .string("fresh"), "action": .string("set_text"), "text": .string("Plan")]

    private func configured(_ effects: MacEffectRecorder) -> AgentMacAccess {
        var access = AgentMacAccess()
        access.front = { self.notes }
        access.available = { true }
        access.inspect = { await effects.inspect($0, $1, $2) }
        return access
    }

    private func inspect(_ turn: AgentWorkTurn, name: String = "Notes") async throws -> AppControlResponse {
        _ = turn.approval(.macInspect, input: [:])
        let response = await turn.execute(.macInspect, ["app": .string(name)])
        XCTAssertFalse(response.text.contains("Private"))
        return try AgentFixture.decode(response)
    }

    func testControlsAreBoundToOneWindowAndSingleUse() async throws {
        let effects = MacEffectRecorder()
        let workspace = AgentWorkspace(ports: .init(mac: configured(effects)))
        let turn = try AgentFixture.begin(workspace)
        let state = try await inspect(turn)
        XCTAssertTrue(state.ok)
        let detail = turn.approval(.macAction, input: ["id": "fresh", "action": "set_text", "text": "Plan"])
        XCTAssertEqual(detail["Window"] as? String, "Roadmap")
        XCTAssertEqual(detail["Application"] as? String, "Notes (fixture.notes)")
        XCTAssertEqual(detail["Control"] as? String, "AXTextField Note title")
        XCTAssertEqual(detail["text"] as? String, "Plan")
        let receipt = await turn.execute(.macAction, proposal)
        XCTAssertTrue(receipt.actionSucceeded)
        XCTAssertEqual(try AgentFixture.decode(receipt).data.object?["deliveryVerified"], .bool(false))
        _ = turn.approval(.macAction, input: ["id": "fresh"])
        let replay = await turn.execute(.macAction, proposal)
        XCTAssertFalse(replay.actionSucceeded)
        let invocations = await effects.values
        XCTAssertEqual(invocations, ["set_text:Plan"])
    }

    func testChangedFrontAppAfterApprovalAndNewTurnCannotAct() async throws {
        let effects = MacEffectRecorder()
        var current = notes
        var mac = configured(effects)
        mac.front = { current }
        let workspace = AgentWorkspace(ports: .init(mac: mac))
        let turn = try AgentFixture.begin(workspace)
        let wrong = try await inspect(turn, name: "Mail")
        XCTAssertFalse(wrong.ok)
        let correct = try await inspect(turn)
        XCTAssertTrue(correct.ok)
        _ = turn.approval(.macAction, input: ["id": "fresh"])
        current = other
        let switched = await turn.execute(.macAction, proposal)
        XCTAssertTrue(switched.text.contains("window_changed"))
        current = notes
        _ = try await inspect(turn)
        let following = try AgentFixture.begin(workspace)
        _ = following.approval(.macAction, input: ["id": "fresh"])
        let stale = await following.execute(.macAction, proposal)
        XCTAssertFalse(stale.actionSucceeded)
        let expired = await turn.execute(.macAction, proposal)
        XCTAssertFalse(expired.actionSucceeded)
        let calls = await effects.values
        XCTAssertEqual(calls, [])
    }

    func testMissingPermissionSecureInputAndWrongTargetRejectWithoutAttempt() async throws {
        let effects = MacEffectRecorder()
        var mac = configured(effects)
        mac.available = { false }
        var turn = try AgentFixture.begin(AgentWorkspace(ports: .init(mac: mac)))
        let blocked = try await inspect(turn)
        XCTAssertFalse(blocked.ok)
        mac.available = { true }
        mac.front = { .init(pid: 89, bundle: "com.apple.Passwords", name: "Passwords") }
        turn = try AgentFixture.begin(AgentWorkspace(ports: .init(mac: mac)))
        let protected = try await inspect(turn, name: "Passwords")
        XCTAssertFalse(protected.ok)
        let normal = configured(effects)
        turn = try AgentFixture.begin(AgentWorkspace(ports: .init(mac: normal)))
        _ = try await inspect(turn)
        _ = turn.approval(.macAction, input: ["id": "fresh"])
        let unavailable = await turn.execute(.macAction, ["id": .string("fresh"), "action": .string("press")])
        XCTAssertFalse(unavailable.actionSucceeded)
        let calls = await effects.values
        XCTAssertEqual(calls, [])
    }

    func testOpenByExactApplicationNameWithoutActuallyLaunching() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("MockNotes.app/Contents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = ["CFBundleIdentifier": notes.bundle, "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(plist).write(to: folder.appendingPathComponent("Info.plist"))
        var mac = configured(MacEffectRecorder())
        mac.locations.roots = [root.resolvingSymlinksInPath()]
        mac.locations.running = { [] }
        var attempts = 0
        mac.launch = { candidate in
            attempts += 1
            XCTAssertEqual(candidate.identifier, self.notes.bundle)
            XCTAssertEqual(candidate.url.lastPathComponent, "MockNotes.app")
            return self.notes
        }
        let turn = try AgentFixture.begin(AgentWorkspace(ports: .init(mac: mac)))
        for name in ["../MockNotes", "file:///tmp/MockNotes.app", "Mock"] {
            let result = await turn.execute(.macOpen, ["name": .string(name)])
            XCTAssertFalse(result.actionSucceeded)
        }
        let result = await turn.execute(.macOpen, ["name": .string("MockNotes")])
        XCTAssertTrue(result.actionSucceeded, result.text)
        XCTAssertEqual(attempts, 1)
    }
}
