import AppKit
import XCTest
import WhytapCaseKit
@testable import Sidekey

@MainActor
final class AgentClipboardTests: XCTestCase {
    func testCurrentPasteboardIsFrozenBeforeApprovalAndOnlyReadOnce() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("first", forType: .string)
        let store = AgentWorkspace(ports: .init(clipboard: { board }))
        let turn = try AgentFixture.begin(store)
        let args: AgentFields = ["kind": .string("text")]
        let unapproved = await turn.execute(.clipboardRead, args)
        XCTAssertFalse(try AgentFixture.decode(unapproved).ok)
        let details = turn.approval(.clipboardRead, input: ["kind": "text"])
        XCTAssertFalse(String(describing: details).contains("first"))
        board.clearContents()
        board.setString("second", forType: .string)
        let changed = await turn.execute(.clipboardRead, args)
        XCTAssertEqual(try AgentFixture.decode(changed).data.object?["code"], .string("clipboard_changed"))
        XCTAssertTrue(store.drafts.isEmpty)
        _ = turn.approval(.clipboardRead, input: ["kind": "text"])
        let accepted = await turn.execute(.clipboardRead, args)
        XCTAssertTrue(try AgentFixture.decode(accepted).ok)
        XCTAssertEqual(store.drafts.first?.text, "second")
        XCTAssertEqual(store.references["clipboard"], store.current)
        let replayed = await turn.execute(.clipboardRead, args)
        XCTAssertFalse(try AgentFixture.decode(replayed).ok)
        XCTAssertEqual(board.string(forType: .string), "second")
        XCTAssertFalse(accepted.actionSucceeded)
        XCTAssertEqual(accepted.workspaceSucceeded, true)
    }

    func testProtectedMarkersOnAnyItemPreventClipboardAccess() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = AgentWorkspace(ports: .init())
        let turn = try AgentFixture.begin(store)
        for marker in ClipboardWatcher.ExclusionMarker.allCases {
            board.clearContents()
            let visible = NSPasteboardItem()
            visible.setString("do not use", forType: .string)
            let privateItem = NSPasteboardItem()
            privateItem.setData(Data(), forType: marker.pasteboardType)
            XCTAssertTrue(board.writeObjects([visible, privateItem]))
            do {
                _ = try await AgentClipboardAccess(board).read(turn, args: ["kind": .string("text")])
                XCTFail("Read a marked board")
            } catch let error as AgentWorkError {
                XCTAssertEqual(error.response.data.object?["code"], .string("clipboard_protected"))
            }
        }
        XCTAssertTrue(store.drafts.isEmpty)
        XCTAssertTrue(store.shots.isEmpty)
    }

    func testMissingPictureCannotSubstituteTextOrScreenshot() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("something copied later", forType: .string)
        let workspace = AgentWorkspace(ports: .init(capture: { _ in XCTFail("new screenshot"); throw AgentWorkError.invalid },
                                                  clipboard: { board }))
        let turn = try AgentFixture.begin(workspace)
        _ = turn.approval(.clipboardRead, input: ["kind": "image"])
        let result = await turn.execute(.clipboardRead, ["kind": .string("image")])
        XCTAssertEqual(try AgentFixture.decode(result).data.object?["code"], .string("no_image"))
        XCTAssertNil(workspace.current)
        XCTAssertFalse(result.text.contains("later"))
    }

    func testLookUpEmbeddedAppAndOpenOnlyRequestedPane() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("ChatGPT.app/Contents/Resources/Skydive.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "test.embedded.dive", "CFBundlePackageType": "APPL"
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let turn = try AgentFixture.begin(AgentWorkspace(ports: .init()))
        var revealed: [URL] = [], opened: [URL] = []
        let access = AgentPermissionAccess(read: { .init(accessibilityGranted: true, microphoneStatus: .denied) },
            screen: { false }, open: { opened.append($0); return true }, reveal: { revealed.append($0) },
            running: { [] }, roots: [root])
        let result = try await access.perform(turn, .appLocate, [
            "name": .string("Skydive"), "host": .string("ChatGPT"), "reveal": .bool(true)
        ])
        XCTAssertEqual(result.data["bundleID"], .string("test.embedded.dive"))
        XCTAssertEqual(revealed.map(\.path), [app.path])
        XCTAssertTrue(opened.isEmpty)
        let status = try await access.perform(turn, .permissions, [:])
        XCTAssertEqual(status.data["scope"], .string("Whytap only"))
        XCTAssertEqual(status.data["screenRecording"], .bool(false))
        let pane = try await access.perform(turn, .permissionOpen, ["pane": .string("screenRecording")])
        XCTAssertEqual(pane.data["permissionChanged"], .bool(false))
        XCTAssertEqual(opened.first?.absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        for (command, args) in [(AgentWorkCommand.appLocate, ["name": AppControlValue.string("/tmp/a")]),
                                (.permissionOpen, ["pane": .string("screenRecording"), "grant": .bool(true)]),
                                (.permissions, ["app": .string("Other")])] {
            do {
                _ = try await access.perform(turn, command, args)
                XCTFail("unexpected access")
            } catch { XCTAssertEqual(error as? AgentWorkError, .invalid) }
        }
        XCTAssertEqual(revealed.count, 1)
        XCTAssertEqual(opened.count, 1)
    }
}
