import CryptoKit
import XCTest
@testable import Sidekey

final class CaseHistoryTests: XCTestCase {
    let literal = "Fake:7d3a-Z9/Key"

    func testCodexMessagesAndCommandOutput() throws {
        for line in [
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"one=Fake:7d3a-Z9\/Key!"}]}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","output":"stderr:\nFake:7d3a-Z9/Key\n..."}}"#,
            #"{"type":"response_item","payload":{"type":"custom_tool_call_output","output":[{"type":"input_text","text":"Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"Fake:7d3a-Z9/Key"}}"#,
            #"{"type":"event_msg","payload":{"type":"exec_command_end","stderr":"Fake:7d3a-Z9/Key"}}"#
        ] {
            XCTAssertEqual(matches(line, .codex), 1)
            XCTAssertEqual(matches(line, .claude), 0)
        }
    }

    func testClaudeMessagesNestedToolResultAndEscapedSecret() throws {
        for line in [
            #"{"type":"user","message":{"content":"env=Fake:7d3a-Z9/Key"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"stdout=Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"\nFake:7d3a-Z9/Key"}]}]}}"#
        ] {
            XCTAssertEqual(matches(line, .claude), 1)
            XCTAssertEqual(matches(line, .codex), 0)
        }
        let line = #"{"type":"user","message":{"content":"first\n\"key\"=Tést-00000000\nlast"}}"#
        XCTAssertEqual(matches(line, .claude, values: ["first\n\"key\"=Tést-00000000\nlast"]), 1)
        XCTAssertEqual(matches(line, .claude, values: ["Te\u{301}st-00000000"]), 0, "Byte exact, no Unicode folding")
    }

    func testNoFalseMatchesOrMetadata() {
        let values = [literal, "true", "FAKE_KEY_0", "[case:hidden]", "localhost", "password", "123", "        ", "zzzzzzzz"]
        for line in [
            #"{"type":"event_msg","payload":{"type":"user_message","message":"whytap case run --only FAKE_KEY_0 'echo $FAKE_KEY_0' [case:hidden] true 123 localhost password zzzzzzzz"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"input_text","text":"Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"response_item","payload":{"type":"function_call_output","output":"fake:7d3a-Z9/Key Fake:7d3a-Z9/Ke XXXXXXXX-Z9/Key"}}"#,
            #"{"type":"user","message":{"content":"[case:hidden]","id":"Fake:7d3a-Z9/Key"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Fake:7d3a-Z9/Key"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","input":{"command":"Fake:7d3a-Z9/Key"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"text","text":"Fake:7d3a"},{"type":"text","text":"-Z9/Key"}]}}"#,
            "Fake:7d3a-Z9/Key"
        ] {
            for source in CaseHistorySource.allCases {
                XCTAssertEqual(matches(line, source, values: values), 0)
            }
        }
        let both = #"{"type":"user","message":{"content":"Fake:7d3a-Z9/Key and Test:7d3a-Z9/Key and Fake:7d3a-Z9/Key"}}"#
        XCTAssertEqual(matches(both, .claude, values: [literal, "Test:7d3a-Z9/Key", "Same:7d3a-Z9/Key"]), 2)
    }

    func testReaderSkipsUnrelatedFilesSymlinksHardLinksAndOldFiles() throws {
        let home = try temporaryHome()
        let reader = reader(home)
        XCTAssertEqual(reader.scan(from: [:]).status, .unavailable)
        let file = try history(home)
        let parent = file.deletingLastPathComponent()
        let outside = home.appendingPathComponent("outside.jsonl")
        try record().write(to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        try FileManager.default.linkItem(at: outside, to: parent.appendingPathComponent("rollout-link.jsonl"))
        try record().write(to: parent.appendingPathComponent("unrelated.jsonl"))
        let old = parent.appendingPathComponent("rollout-old.jsonl")
        try record().write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: old.path)
        let other = home.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try record().write(to: other.appendingPathComponent("rollout-other.jsonl"))
        try FileManager.default.createSymbolicLink(at: parent.deletingLastPathComponent().appendingPathComponent("02"),
                                                   withDestinationURL: other)
        let pass = reader.scan(from: [:])
        XCTAssertTrue(pass.matches.isEmpty)
        XCTAssertTrue(pass.positions.isEmpty)
        XCTAssertEqual(pass.status, .waiting)
        try FileManager.default.moveItem(at: home.appendingPathComponent(".codex"), to: home.appendingPathComponent("moved"))
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".codex"),
                                                   withDestinationURL: home.appendingPathComponent("moved"))
        XCTAssertEqual(reader.scan(from: [:]).status, .unavailable)
    }

    func testReaderCompletesPartialRecordWithoutRepeatingThenHandlesTruncationAndReplacement() throws {
        let home = try temporaryHome()
        let file = try history(home)
        let reader = reader(home)
        let line = record()
        let split = try XCTUnwrap(line.range(of: Data("7d3a".utf8))).upperBound
        try (Data("not json\n".utf8) + line.prefix(split)).write(to: file)
        let partial = reader.scan(from: [:])
        XCTAssertTrue(partial.matches.isEmpty)
        try append(line[split...], to: file)
        let full = reader.scan(from: partial.positions)
        XCTAssertEqual(full.matches.count, 1)
        XCTAssertTrue(reader.scan(from: full.positions).matches.isEmpty)
        try line.write(to: file)
        let truncated = reader.scan(from: full.positions)
        XCTAssertEqual(truncated.matches.count, 1)
        try line.write(to: file, options: .atomic)
        XCTAssertEqual(reader.scan(from: truncated.positions).matches.count, 1)
    }

    func testBoundedTailAndCatchUpWithLargeFollowingOutputAndOtherChats() throws {
        let home = try temporaryHome()
        let file = try history(home)
        let reader = reader(home)
        let huge = Data(repeating: 65, count: CaseHistoryReader.tail + 200)
        try (record() + huge + Data([10])).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        let cold = reader.scan(from: [:])
        XCTAssertTrue(cold.matches.isEmpty, "Do not backfill the entire archive")
        try append(record() + huge + Data([10]), to: file)
        for i in 1...23 {
            let recent = file.deletingLastPathComponent().appendingPathComponent("rollout-\(i).jsonl")
            try Data("{}\n".utf8).write(to: recent)
        }
        let catchUp = reader.scan(from: cold.positions)
        XCTAssertEqual(catchUp.positions.count, 24)
        XCTAssertEqual(catchUp.matches.count, 1)
        XCTAssertTrue(reader.scan(from: catchUp.positions).matches.isEmpty)
    }

    @MainActor
    func testOptInBackgroundCheckDoesNotTouchIdleTimerOrVaultAndResumesAfterAutoLock() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        let claude = try history(home, source: .claude)
        let line = Data("{\"type\":\"user\",\"message\":{\"content\":\"\(literal)\"}}\n".utf8)
        try line.write(to: claude)
        let defaults = try temporaryDefaults()
        let check = CaseHistoryCheck(home: home, defaults: defaults, interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let vm = stubs.model(service)
        try await vm.unlock()
        XCTAssertTrue(check.sources.isEmpty)
        XCTAssertTrue(check.status.isEmpty)
        try Data("{}\n".utf8).write(to: file)
        vm.setHistoryCheck(true, for: .codex)
        try await eventually { check.status[.codex] == .watching }
        XCTAssertEqual(stubs.idle.count, 1)
        XCTAssertTrue(check.findings.isEmpty)
        XCTAssertNil(check.status[.claude])
        let first = try XCTUnwrap(stubs.idle.first)
        first()
        XCTAssertFalse(vm.isUnlocked)
        try append(record(), to: file)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty)
        XCTAssertEqual(stubs.unlockCount, 1)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let hit = try XCTUnwrap(check.findings.first)
        XCTAssertEqual(hit.source, .codex)
        XCTAssertEqual(vm.historyKey(hit.key)?.name, "FAKE_KEY_0")
        XCTAssertEqual(vm.historyKey(hit.key)?.project, "General")
        XCTAssertFalse(String(describing: check.findings).contains(literal))
        check.dismiss()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty, "A dismissed record must not be replayed")
        vm.lock()
        XCTAssertNil(vm.historyKey(hit.key))
        try await vm.unlock()
        vm.setHistoryCheck(true, for: .claude)
        try await eventually { check.findings.contains(.init(source: .claude, key: hit.key)) }
        XCTAssertEqual(check.findings.count, 1)
        vm.setHistoryCheck(false, for: .claude)
        vm.setHistoryCheck(false, for: .codex)
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty)
        XCTAssertTrue(check.status.isEmpty)
        try append(record(), to: file)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(check.findings.isEmpty)
        XCTAssertEqual(stubs.unlockCount, 3)
        XCTAssertEqual(stubs.idle.count, 3)
        XCTAssertEqual(stubs.loads, 1)
        XCTAssertEqual(try Data(contentsOf: claude), line)
        XCTAssertEqual(try Data(contentsOf: file), Data("{}\n".utf8) + record() + record())
    }

    @MainActor
    func testDismissSkipsConsumedRecordsButAllowsTheSameKeyInNewMessagesAndSessions() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        try record().write(to: file)
        let check = CaseHistoryCheck(home: home, defaults: try temporaryDefaults(), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let vm = stubs.model(service)
        try await vm.unlock()
        vm.setHistoryCheck(true, for: .codex)
        try await eventually { check.notice != nil }
        let first = try XCTUnwrap(check.notice?.id)
        let hit = try XCTUnwrap(check.findings.first)
        check.dismiss()
        vm.lock()
        try await vm.unlock()
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty)
        try append(record(), to: file)
        try await eventually { check.notice != nil }
        let second = try XCTUnwrap(check.notice?.id)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(check.findings, [hit])
        check.dismiss()
        let nextChat = file.deletingLastPathComponent().appendingPathComponent("rollout-new-session.jsonl")
        try record().write(to: nextChat)
        try await eventually { check.notice != nil }
        let third = try XCTUnwrap(check.notice?.id)
        XCTAssertNotEqual(second, third)
        XCTAssertEqual(check.findings, [hit])
        check.dismiss()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty)
        vm.lock()
    }

    @MainActor
    func testBothViewsShareOneCheckAndCancellationDoesNotAdvanceTheCursor() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        try record().write(to: file)
        let defaults = try temporaryDefaults()
        let check = CaseHistoryCheck(home: home, defaults: defaults, interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let drawer = stubs.model(service)
        let toolbox = stubs.model(service)
        try await drawer.unlock()
        try await toolbox.unlock()
        drawer.setHistoryCheck(true, for: .codex)
        toolbox.setHistoryCheck(false, for: .codex)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.findings.isEmpty)
        toolbox.setHistoryCheck(true, for: .codex)
        drawer.lock()
        try await eventually { check.notice != nil }
        XCTAssertEqual(check.findings.count, 1)
        let id = try XCTUnwrap(check.findings.first?.key)
        XCTAssertNil(drawer.historyKey(id))
        XCTAssertEqual(toolbox.historyKey(id)?.name, "FAKE_KEY_0")
        toolbox.lock()
        XCTAssertNil(check.notice)
        XCTAssertNil(toolbox.historyKey(id))
        XCTAssertEqual(stubs.unlockCount, 2)
        XCTAssertEqual(stubs.idle.count, 2)
        XCTAssertEqual(stubs.loads, 1)
    }

    @MainActor
    func testRotationRetiresOldFindingAndOneBatchProducesOneNotice() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        try (record() + record()).write(to: file)
        let check = CaseHistoryCheck(home: home, defaults: try temporaryDefaults(), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal, literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let vm = stubs.model(service)
        try await vm.unlock()
        vm.setHistoryCheck(true, for: .codex)
        try await eventually { check.notice != nil }
        let notice = try XCTUnwrap(check.notice?.id)
        XCTAssertEqual(check.findings.count, 2)
        stubs.allowChanges = true
        try service.mutate { $0.values[0].value = "rotated-demo-value" }
        XCTAssertEqual(check.findings.count, 1)
        XCTAssertEqual(check.notice?.id, notice)
        try service.mutate { $0.values[1].value = "second-rotation" }
        XCTAssertTrue(check.findings.isEmpty)
        XCTAssertNil(check.notice)
        try append(record(), to: file)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(check.notice)
        let line = #"{"type":"event_msg","payload":{"type":"agent_message","message":"rotated-demo-value"}}"#
        try append(Data((line + "\n").utf8), to: file)
        try await eventually { check.notice != nil }
        XCTAssertEqual(check.findings.count, 1)
        XCTAssertNotEqual(check.notice?.id, notice)
        vm.lock()
    }

    @MainActor
    func testBrokerLoadCannotStartChecksAndRestartDoesNotReplay() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        let defaults = try temporaryDefaults()
        let stubs = Stubs(payload: payload([literal]))
        try record().write(to: file)
        for pass in 1...2 {
            let check = CaseHistoryCheck(home: home, defaults: defaults, interval: .milliseconds(20))
            let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
            try service.loadIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertTrue(check.status.isEmpty)
            let vm = stubs.model(service)
            try await vm.unlock()
            if pass == 1 { vm.setHistoryCheck(true, for: .codex) }
            try await eventually { check.status[.codex] == .watching }
            XCTAssertEqual(check.notice != nil, pass == 1)
            vm.lock()
            XCTAssertNil(check.notice)
        }
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("case.history.") {
            guard let data = value as? Data else { continue }
            let json = String(decoding: data, as: UTF8.self)
            for forbidden in [literal, "Fake:", "FAKE_KEY_0", "rollout", file.path, "user_message",
                              stubs.payload.secrets[0].id.uuidString] {
                XCTAssertFalse(json.contains(forbidden))
            }
        }
    }

    @MainActor
    private func eventually(_ predicate: () -> Bool) async throws {
        for _ in 0..<150 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("No background result")
    }

    private func temporaryDefaults() throws -> UserDefaults {
        let suite = "CaseHistoryTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func temporaryHome() throws -> URL {
        // URL.resolvingSymlinksInPath shortens /private/var back to /var.
        // Match the reader's no-symlink contract for the test root too.
        let root = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(root) }
        let home = URL(fileURLWithPath: String(cString: root)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        return home
    }

    private func history(_ home: URL, source: CaseHistorySource = .codex) throws -> URL {
        let dir = home.appendingPathComponent(source.folder).appendingPathComponent(source == .codex ? "2026/12/01" : "-temp")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(source == .codex ? "rollout-fixture.jsonl" : "fixture.jsonl")
    }

    private func append(_ data: Data, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func record() -> Data {
        Data("{\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"\(literal)\"}}\n".utf8)
    }

    private func reader(_ home: URL) -> CaseHistoryReader {
        CaseHistoryReader(home: home, source: .codex, matcher: CaseHistoryMatcher(payload([literal])))
    }

    private func matches(_ line: String, _ source: CaseHistorySource, values: [String]? = nil) -> Int {
        var ids: Set<UUID> = []
        CaseHistoryMatcher(payload(values ?? [literal])).inspect(Data(line.utf8), from: source, matches: &ids)
        return ids.count
    }

    private func payload(_ values: [String]) -> CaseVaultPayload {
        var result = CaseVaultPayload()
        for (index, value) in values.enumerated() {
            let id = UUID()
            result.secrets.append(CaseSecret(id: id, name: "FAKE_KEY_\(index)", projectID: CaseProject.generalID,
                description: "", copyCount: 0, lastCopiedAt: nil, createdAt: Date(), updatedAt: Date()))
            result.values.append(CaseSecretValue(secretID: id, value: value))
        }
        return result
    }
}

private final class Stubs: CaseVaultStoring, CaseVaultKeyProviding, CaseAuthenticating, CasePasteboardWriting, CaseIdleLockCancellable {
    var payload: CaseVaultPayload
    var idle: [@MainActor () -> Void] = []
    var unlockCount = 0
    var loads = 0
    var allowChanges = false
    var isCancelled = false
    init(payload: CaseVaultPayload) { self.payload = payload }

    @MainActor func model(_ service: CaseVaultService) -> CaseViewModel {
        CaseViewModel(service: service, authenticator: self, pasteboard: self, scheduleIdleLock: { delay, action in
            XCTAssertEqual(delay, 900)
            self.idle.append(action)
            return self
        })
    }

    func cancel() {}
    func authenticate(reason: String) async throws { unlockCount += 1 }
    func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
    func load(using key: SymmetricKey) throws -> CaseVaultPayload { loads += 1; return payload }
    func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws {
        XCTAssertTrue(allowChanges)
        self.payload = payload
    }
    func reset() throws { XCTFail("Unexpected reset") }
    func writeString(_ value: String) { XCTFail("Unexpected copy") }
}
