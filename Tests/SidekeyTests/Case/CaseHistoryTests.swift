import CryptoKit
import SwiftUI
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
        let truncated = reader.scan(from: full.positions, events: full.events)
        XCTAssertTrue(truncated.matches.isEmpty)
        try line.write(to: file, options: .atomic)
        XCTAssertTrue(reader.scan(from: truncated.positions, events: truncated.events).matches.isEmpty)
    }

    func testBoundedTailAndCatchUpWithLargeFollowingOutputAndOtherChats() throws {
        let home = try temporaryHome()
        let file = try history(home)
        let reader = reader(home)
        let huge = Data(repeating: 65, count: 600 * 1024)
        try (record(at: Date(timeIntervalSinceNow: -3600)) + huge + Data([10])).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        let cold = reader.scan(from: [:])
        XCTAssertTrue(cold.matches.isEmpty)
        XCTAssertTrue(cold.positions.isEmpty, "Skip untouched files that predate launch")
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
    func testColdStartLateDiscoveryAndRestartNeverCreateOldAlertsOrUnreadEntries() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let file = try history(home)
        let late = try history(home, source: .claude)
        let launch = Date(timeIntervalSinceNow: -30)
        let old = record(at: launch.addingTimeInterval(-1))
        let claude = #"{"type":"user","uuid":"old","message":{"content":"Fake:7d3a-Z9/Key"}}"#
        try old.write(to: file)
        try stamped(claude, at: launch.addingTimeInterval(-60)).write(to: late)
        try FileManager.default.setAttributes([.modificationDate: launch.addingTimeInterval(-60)], ofItemAtPath: late.path)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: launch, interval: .milliseconds(20))
        let second = "Fresh-Demo-000002"
        let stubs = Stubs(payload: payload([literal, second]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let hub = LocalNotificationHub(directory: home, caseCheck: check)
        try await vm.unlock()
        try await eventually { defaults.data(forKey: "case.history.position.codex") != nil }
        XCTAssertNil(defaults.data(forKey: "case.history.position.claude"))
        XCTAssertNil(check.notice)
        XCTAssertTrue(hub.isHistoryEmpty)
        XCTAssertEqual(hub.unreadCount, 0)
        // Merely opening the chat makes an old file recent. Its real events are old.
        try append(stamped(#"{"type":"user","message":{"content":"ordinary"}}"#), to: late)
        try await eventually { defaults.data(forKey: "case.history.position.claude") != nil }
        XCTAssertNil(check.notice)
        XCTAssertTrue(hub.isHistoryEmpty)
        XCTAssertEqual(hub.unreadCount, 0)

        let fresh = record(at: launch.addingTimeInterval(10))
        try append(fresh, to: file)
        try await eventually { check.notice != nil }
        let first = try XCTUnwrap(check.notice)
        check.finishedPresenting(first.id)
        XCTAssertEqual(hub.unreadCount, 1)
        vm.lock()
        try (old + fresh + fresh).write(to: file, options: .atomic)
        try await vm.unlock()
        try await eventually {
            guard let data = defaults.data(forKey: "case.history.position.codex"),
                  let positions = try? JSONDecoder().decode(CaseHistoryReader.Positions.self, from: data) else { return false }
            return positions.count == 2
        }
        XCTAssertNil(check.notice)
        XCTAssertEqual(hub.caseEntries, [first])
        XCTAssertEqual(hub.unreadCount, 1)
        vm.lock()

        let restart = Date(timeIntervalSinceNow: -5)
        let later = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: restart, interval: .milliseconds(20))
        let newHub = LocalNotificationHub(directory: home, caseCheck: later)
        let next = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: later))
        let before = defaults.data(forKey: "case.history.position.codex")
        // The entire snapshot, including the former live match, predates this process.
        try (old + fresh).write(to: file, options: .atomic)
        try await next.unlock()
        try await eventually { defaults.data(forKey: "case.history.position.codex") != before }
        XCTAssertNil(later.notice)
        XCTAssertTrue(newHub.isHistoryEmpty)
        XCTAssertEqual(newHub.unreadCount, 0)
        let key = stubs.payload.secrets[0].id
        XCTAssertTrue(next.detectedInAIChat(key))
        let checkpoint = defaults.data(forKey: "case.history.position.codex")
        try append(record(), to: file)
        try await eventually { defaults.data(forKey: "case.history.position.codex") != checkpoint }
        XCTAssertNil(later.notice)
        XCTAssertTrue(newHub.isHistoryEmpty)
        try append(record(value: second), to: file)
        try await eventually { later.notice != nil }
        XCTAssertEqual(later.notice?.keyID, stubs.payload.secrets[1].id)
        XCTAssertEqual(newHub.unreadCount, 1)
        next.lock()
    }

    func testCodexAndClaudeRequireRecognizableEventTimesEvenForNewFiles() throws {
        let home = try temporaryHome()
        let launch = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2025-01-02T03:04:05.100Z")
        for source in [CaseHistorySource.codex, .claude] {
            let file = try history(home, source: source)
            let reader = CaseHistoryReader(home: home, source: source, matcher: CaseHistoryMatcher(payload([literal])),
                                           launchedAt: launch)
            let body = source == .codex
                ? #""type":"event_msg","payload":{"type":"user_message","message":"Fake:7d3a-Z9/Key"}"#
                : #""type":"user","message":{"content":"Fake:7d3a-Z9/Key"}"#
            for (timestamp, accepted) in [
                (nil, false), ("not a timestamp", false), ("2025-01-02T03:04:05.099Z", false),
                ("2025-01-02T03:04:05.123Z", true), ("2025-01-02T03:04:05.123456Z", true),
                ("2025-01-02T03:04:06Z", true), ("2025-01-02T04:04:06.010+01:00", true)
            ] as [(String?, Bool)] {
                let stamp = timestamp.map { "\"timestamp\":\"\($0)\"," } ?? ""
                try Data("{\(stamp)\(body)}\n".utf8).write(to: file)
                XCTAssertEqual(!reader.scan(from: [:]).matches.isEmpty, accepted, source.title)
            }
        }
    }

    func testCodexCallMirrorsAcrossPollsAndReplayedBatchStayQuietButNewCallWarns() throws {
        let home = try temporaryHome()
        let file = try history(home)
        let scan = reader(home)
        let start = Date(timeIntervalSinceNow: -20)
        let command = #"{"type":"event_msg","payload":{"type":"exec_command_end","call_id":"a","stdout":"Fake:7d3a-Z9/Key","aggregated_output":"Fake:7d3a-Z9/Key"}}"#
        let output = #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"a","output":"Process exited with code 0\nOutput:\nFake:7d3a-Z9/Key"}}"#
        let custom = #"{"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"a","output":[{"type":"input_text","text":"Fake:7d3a-Z9/Key"}]}}"#
        let first = stamped(command, at: start)
        let second = stamped(command.replacingOccurrences(of: "\"a\"", with: "\"b\""), at: start.addingTimeInterval(1))
        try (first + second).write(to: file)
        var pass = scan.scan(from: [:])
        XCTAssertEqual(pass.matches.count, 1)
        for copy in [first, second, stamped(output), stamped(custom)] {
            try append(copy, to: file)
            pass = scan.scan(from: pass.positions, events: pass.events)
            XCTAssertTrue(pass.matches.isEmpty)
        }
        try (first + second).write(to: file, options: .atomic)
        pass = scan.scan(from: pass.positions, events: pass.events)
        XCTAssertTrue(pass.matches.isEmpty)
        try append(stamped(output.replacingOccurrences(of: "\"a\"", with: "\"c\"")), to: file)
        pass = scan.scan(from: pass.positions, events: pass.events)
        XCTAssertEqual(pass.matches.count, 1)
    }

    func testThreeCodexOutputFormsWithoutIDsAreOneEventAcrossSeparateScans() throws {
        let home = try temporaryHome()
        let file = try history(home)
        let scan = reader(home)
        let start = Date(timeIntervalSinceNow: -10)
        let command = #"{"type":"event_msg","payload":{"type":"exec_command_end","stdout":"Fake:7d3a-Z9/Key"}}"#
        let output = #"{"type":"response_item","payload":{"type":"function_call_output","output":"Fake:7d3a-Z9/Key"}}"#
        let custom = #"{"type":"response_item","payload":{"type":"custom_tool_call_output","output":[{"type":"input_text","text":"Output:\nFake:7d3a-Z9/Key"}]}}"#
        try stamped(command, at: start).write(to: file)
        var pass = scan.scan(from: [:])
        XCTAssertEqual(pass.matches.count, 1)
        for copy in [stamped(output, at: start), stamped(custom, at: start.addingTimeInterval(0.1))] {
            try append(copy, to: file)
            pass = scan.scan(from: pass.positions, events: pass.events)
            XCTAssertTrue(pass.matches.isEmpty)
        }
        try append(stamped(output, at: start.addingTimeInterval(0.2)), to: file)
        pass = scan.scan(from: pass.positions, events: pass.events)
        XCTAssertEqual(pass.matches.count, 1)
    }

    func testNoIDCodexMirrorsAndClaudeUUIDsStillAllowANewMessageWithIdenticalText() throws {
        let home = try temporaryHome()
        let start = Date(timeIntervalSinceNow: -20)
        let user = #"{"type":"event_msg","payload":{"type":"user_message","message":"Fake:7d3a-Z9/Key"}}"#
        let mirror = #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fake:7d3a-Z9/Key"}]}}"#
        let command = #"{"type":"event_msg","payload":{"type":"exec_command_end","aggregated_output":"Fake:7d3a-Z9/Key\n"}}"#
        let output = #"{"type":"response_item","payload":{"type":"function_call_output","output":"Exit code: 0\nOutput:\nFake:7d3a-Z9/Key"}}"#
        let project = #"{"type":"user","uuid":"m1","message":{"role":"user","content":"Fake:7d3a-Z9/Key"}}"#
        for (source, original, copy, next) in [
            (CaseHistorySource.codex, user, mirror, user),
            (.codex, command, output, command),
            (.claude, project, project, project.replacingOccurrences(of: "m1", with: "m2"))
        ] {
            let file = try history(home, source: source)
            let scan = CaseHistoryReader(home: home, source: source, matcher: CaseHistoryMatcher(payload([literal])),
                                         launchedAt: start.addingTimeInterval(-10))
            let first = stamped(original, at: start)
            try first.write(to: file)
            var pass = scan.scan(from: [:])
            XCTAssertEqual(pass.matches.count, 1)
            try append(first, to: file)
            pass = scan.scan(from: pass.positions, events: pass.events)
            XCTAssertTrue(pass.matches.isEmpty)
            try append(stamped(copy, at: start.addingTimeInterval(0.1)), to: file)
            pass = scan.scan(from: pass.positions, events: pass.events)
            XCTAssertTrue(pass.matches.isEmpty)
            try append(stamped(next, at: start.addingTimeInterval(0.2)), to: file)
            pass = scan.scan(from: pass.positions, events: pass.events)
            XCTAssertEqual(pass.matches.count, 1)
        }
    }

    @MainActor
    func testEverySourceIsAutomaticEvenWithObsoleteEmptyOrPartialPreferences() async throws {
        for selection: [String: Date]? in [nil, [:], ["codex": Date()], ["claude": Date()]] {
            let defaults = try temporaryDefaults()
            if let selection { defaults.set(selection, forKey: "case.history.sources") }
            let home = try temporaryHome()
            let file = try history(home)
            let claude = try history(home, source: .claude)
            let second = "Claude-Demo-000002"
            try record().write(to: file)
            try stamped("{\"type\":\"user\",\"message\":{\"content\":\"\(second)\"}}").write(to: claude)
            let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
            let stubs = Stubs(payload: payload([literal, second]))
            let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
            try await vm.unlock()
            try await eventually { check.notifications.count == 2 }
            XCTAssertEqual(Set(check.notifications.map(\.source)), [.codex, .claude])
            check.finishedPresenting(try XCTUnwrap(check.notice?.id))
            try await Task.sleep(for: .milliseconds(70))
            XCTAssertNil(check.notice)
            XCTAssertEqual(check.notifications.count, 2)
            vm.lock()
            XCTAssertTrue(check.notifications.isEmpty)
        }
    }

    @MainActor
    func testClearSeparatesCaseFromAnArchivedSourceEvenWithTheSameName() async throws {
        let home = try temporaryHome()
        let check = CaseHistoryCheck(home: home, defaults: try temporaryDefaults(),
                                     launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let hub = LocalNotificationHub(directory: home, caseCheck: check)
        hub.setSuspended(true)
        try record().write(to: history(home))
        try await vm.unlock()
        defer { vm.lock() }
        try await eventually { hub.caseEntries.count == 1 }
        let item = LocalNotificationEvent(id: "case:ordinary", source: "case", sourceName: "Case",
                                          title: "Test", body: "", link: nil, timestamp: Date())
        await hub.receive(item)
        await hub.clear(source: item.source)
        XCTAssertTrue(hub.history.isEmpty)
        XCTAssertEqual(hub.caseEntries.count, 1)
        await hub.receive(item)
        let archive = home.appendingPathComponent("history.json")
        let before = try Data(contentsOf: archive)
        hub.clearCaseNotifications()
        XCTAssertTrue(hub.caseEntries.isEmpty)
        XCTAssertEqual(hub.history, [item])
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    @MainActor
    func testSameNameDifferentProjectsUseTheValueAndFileSourceAndStayOutOfNotifyArchive() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let file = try history(home)
        let claude = try history(home, source: .claude)
        let name = "OPENAI_API_KEY"
        let second = "Example-" + UUID().uuidString
        var vault = payload([literal, second])
        for (index, label) in ["Demo Shop", "Demo API"].enumerated() {
            let project = CaseProject(id: UUID(), name: label, description: "", createdAt: Date(), updatedAt: Date())
            vault.projects.append(project)
            vault.secrets[index].projectID = project.id
            vault.secrets[index].name = name
        }
        let codexLine = stamped("{\"type\":\"response_item\",\"payload\":{\"type\":\"function_call_output\",\"output\":\"stdout: \(literal)\"}}")
        let claudeLine = stamped("{\"type\":\"user\",\"message\":{\"content\":\"Use \(second)\"}}")
        try stamped("{\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"echo $\(name)\"}}").write(to: file)
        try stamped("{\"type\":\"user\",\"message\":{\"content\":\"\(name) [case:hidden]\"}}").write(to: claude)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: vault)
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let hub = LocalNotificationHub(directory: home, caseCheck: check) { _ in XCTFail("No ordinary popup or sound") }
        let archive = home.appendingPathComponent("history.json")
        try await vm.unlock()
        try await eventually {
            [CaseHistorySource.codex, .claude].allSatisfy { defaults.data(forKey: "case.history.position." + $0.rawValue) != nil }
        }
        XCTAssertNil(check.notice)
        XCTAssertTrue(hub.isHistoryEmpty)
        try append(codexLine, to: file)
        try await eventually { check.notice != nil }
        let shop = try XCTUnwrap(check.notice)
        XCTAssertEqual(shop.keyID, vault.secrets[0].id)
        XCTAssertEqual(shop.name, name)
        XCTAssertEqual(shop.project, "Demo Shop")
        XCTAssertEqual(shop.source.title, "Codex")
        XCTAssertEqual(shop.source.logo, "codex")
        check.finishedPresenting(shop.id)
        try append(claudeLine, to: claude)
        try await eventually { check.notice != nil }
        let api = try XCTUnwrap(check.notice)
        XCTAssertEqual(api.keyID, vault.secrets[1].id)
        XCTAssertEqual(api.name, name)
        XCTAssertEqual(api.project, "Demo API")
        XCTAssertEqual(api.source.title, "Claude Code")
        XCTAssertEqual(api.source.logo, "claude-code")
        XCTAssertEqual(hub.caseEntries, [api, shop])
        XCTAssertEqual(hub.unreadCount, 2)
        XCTAssertNil(hub.current)
        XCTAssertTrue(hub.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        for forbidden in [literal, second, "Fake:", "stdout:", "Use "] {
            XCTAssertFalse(String(describing: hub.caseEntries).contains(forbidden))
        }
        vm.lock()
        XCTAssertTrue(hub.isHistoryEmpty)
        XCTAssertEqual(hub.unreadCount, 0)
        XCTAssertNil(check.notice)
        try await vm.unlock()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertNil(check.notice)
        XCTAssertEqual(hub.caseEntries, [api, shop])
        await hub.markRead()
        XCTAssertEqual(hub.unreadCount, 0)
        XCTAssertEqual(try Data(contentsOf: archive), Data("[]".utf8))
        let readEntries = hub.caseEntries
        try renderNotify(hub, home: home, defaults: defaults, name: "notify-unlocked")
        vm.lock()
        try renderNotify(hub, home: home, defaults: defaults, name: "notify-locked")
        XCTAssertTrue(hub.isHistoryEmpty)
        try await vm.unlock()
        XCTAssertEqual(hub.caseEntries, readEntries)
        XCTAssertEqual(hub.unreadCount, 0)
        await hub.clear()
        XCTAssertTrue(hub.isHistoryEmpty)
        vm.lock()
    }

    @MainActor
    func testAutomaticCheckDoesNotTouchIdleTimerOrVaultAndResumesAfterAutoLock() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        let defaults = try temporaryDefaults()
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let line = record()
        let split = try XCTUnwrap(line.range(of: Data("7d3a".utf8))).upperBound
        try line.prefix(split).write(to: file)
        try await vm.unlock()
        let key = "case.history.position.codex"
        try await eventually { defaults.data(forKey: key) != nil }
        let checkpoint = defaults.data(forKey: key)
        XCTAssertEqual(stubs.idle.count, 1)
        XCTAssertNil(check.notice)
        let first = try XCTUnwrap(stubs.idle.first)
        first()
        XCTAssertFalse(vm.isUnlocked)
        let suffix = Data(repeating: 65, count: 600 * 1024) + Data([10])
        try append(line[split...] + suffix, to: file)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(check.notice)
        XCTAssertEqual(defaults.data(forKey: key), checkpoint)
        XCTAssertEqual(stubs.unlockCount, 1)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let hit = try XCTUnwrap(check.notice)
        XCTAssertEqual(hit.source, .codex)
        XCTAssertEqual(hit.name, "FAKE_KEY_0")
        XCTAssertEqual(hit.project, "General")
        XCTAssertEqual(stubs.unlockCount, 2)
        XCTAssertEqual(stubs.idle.count, 2)
        XCTAssertEqual(stubs.loads, 1)
        XCTAssertEqual(try Data(contentsOf: file), line + suffix)
        stubs.idle[1]()
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.notifications.isEmpty)
    }

    @MainActor
    func testOnePerKeyAcrossMessagesChatsSourcesClearAndRestart() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let file = try history(home)
        let secondFile = file.deletingLastPathComponent().appendingPathComponent("rollout-another.jsonl")
        try record().write(to: file)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let key = stubs.payload.secrets[0].id
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let hub = LocalNotificationHub(directory: home, caseCheck: check)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let first = try XCTUnwrap(check.notice)
        check.finishedPresenting(first.id)
        XCTAssertEqual(defaults.stringArray(forKey: CaseHistoryCheck.detectedIDsKey), [key.uuidString])
        XCTAssertFalse(SettingsSyncItem.syncsPreference(CaseHistoryCheck.detectedIDsKey))
        XCTAssertNil(ConfigBackupRegistry.entries[CaseHistoryCheck.detectedIDsKey])
        XCTAssertTrue(vm.detectedInAIChat(key))
        vm.lock()
        XCTAssertFalse(vm.detectedInAIChat(key))
        XCTAssertTrue(hub.isHistoryEmpty)
        try append(record(), to: file)
        try record().write(to: secondFile)
        let claude = try history(home, source: .claude)
        try stamped("{\"type\":\"user\",\"message\":{\"content\":\"\(literal)\"}}").write(to: claude)
        try await vm.unlock()
        try await eventually { defaults.data(forKey: "case.history.position.claude") != nil }
        XCTAssertNil(check.notice)
        XCTAssertEqual(hub.caseEntries, [first])
        XCTAssertEqual(hub.unreadCount, 1)
        await hub.clear()
        XCTAssertTrue(hub.isHistoryEmpty)
        XCTAssertTrue(vm.detectedInAIChat(key))
        let cursor = defaults.data(forKey: "case.history.position.codex")
        try append(record(), to: secondFile)
        try await eventually { defaults.data(forKey: "case.history.position.codex") != cursor }
        XCTAssertNil(check.notice)
        XCTAssertTrue(hub.isHistoryEmpty)
        vm.lock()

        let later = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -1), interval: .milliseconds(20))
        let next = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: later))
        let previous = defaults.data(forKey: "case.history.position.codex")
        try append(record(), to: file)
        try await next.unlock()
        try await eventually { defaults.data(forKey: "case.history.position.codex") != previous }
        XCTAssertTrue(next.detectedInAIChat(key))
        XCTAssertNil(later.notice)
        XCTAssertTrue(later.notifications.isEmpty)
        next.lock()
    }

    @MainActor
    func testDetectionSurvivesMetadataChangesAndFailedSaveButResetsOnRotationAndDeletion() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let file = try history(home)
        try record().write(to: file)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let key = stubs.payload.secrets[0].id
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let first = try XCTUnwrap(check.notice)
        check.finishedPresenting(first.id)
        stubs.allowChanges = true
        try vm.renameSecret(key, rawName: "LOCAL_DEMO")
        try vm.replaceSecret(key, rawName: "TEST_ENDPOINT", newValue: literal)
        let project = try vm.createProject(name: "New Project", description: "")
        try vm.moveSecret(key, toProject: project)
        try vm.setSecretDescription(key, "Synthetic")
        XCTAssertTrue(vm.detectedInAIChat(key))
        XCTAssertEqual(check.notifications.map(\.id), [first.id])
        XCTAssertEqual(check.notifications.first?.project, "New Project")
        XCTAssertEqual(check.notifications.first?.name, "TEST_ENDPOINT")
        let updated = "ROTATED-Demo-000002"
        stubs.failSave = true
        XCTAssertThrowsError(try vm.replaceSecret(key, rawName: "TEST_ENDPOINT", newValue: updated))
        XCTAssertTrue(vm.detectedInAIChat(key))
        stubs.failSave = false
        check.clearNotifications()
        let cursor = defaults.data(forKey: "case.history.position.codex")
        try append(record(), to: file)
        try await eventually { defaults.data(forKey: "case.history.position.codex") != cursor }
        XCTAssertTrue(check.notifications.isEmpty)
        XCTAssertNil(check.notice)
        try vm.replaceSecret(key, rawName: "TEST_ENDPOINT", newValue: updated)
        XCTAssertFalse(vm.detectedInAIChat(key))
        XCTAssertNil(defaults.object(forKey: CaseHistoryCheck.detectedIDsKey))
        try append(record(value: updated), to: file)
        try await eventually { check.notice != nil }
        XCTAssertNotEqual(check.notice?.id, first.id)
        XCTAssertEqual(check.notifications.count, 1)
        XCTAssertTrue(vm.detectedInAIChat(key))
        try vm.deleteSecret(key)
        XCTAssertFalse(vm.detectedInAIChat(key))
        XCTAssertNil(defaults.object(forKey: CaseHistoryCheck.detectedIDsKey))
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.notifications.isEmpty)
        vm.lock()
    }

    @MainActor
    func testEveryKeyInLargeBatchGetsOneRowEvenWhenBothSourcesMatch() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let file = try history(home)
        let claude = try history(home, source: .claude)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload(Array(repeating: literal, count: 501)))
        let expected = Set(stubs.payload.secrets.map(\.id))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        try record().write(to: file)
        try stamped("{\"type\":\"user\",\"message\":{\"content\":\"\(literal)\"}}").write(to: claude)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        check.finishedPresenting(try XCTUnwrap(check.notice?.id))
        XCTAssertEqual(check.notifications.count, 501)
        XCTAssertEqual(Set(check.notifications.map(\.keyID)), expected)
        XCTAssertEqual(check.detectedKeyIDs, expected)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(check.notice)
        XCTAssertEqual(check.notifications.count, 501)
        vm.lock()
    }

    @MainActor
    func testBothViewsShareOneCheckAndCancellationDoesNotAdvanceTheCursor() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        try record().write(to: file)
        let defaults = try temporaryDefaults()
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let drawer = stubs.model(service)
        let toolbox = stubs.model(service)
        try await drawer.unlock()
        drawer.lock()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(check.notice)
        XCTAssertNil(defaults.data(forKey: "case.history.position.codex"))
        try await toolbox.unlock()
        try await eventually { check.notice != nil }
        let first = try XCTUnwrap(check.notice)
        try await drawer.unlock()
        toolbox.lock()
        XCTAssertEqual(check.notifications, [first])
        check.finishedPresenting(first.id)
        XCTAssertFalse(toolbox.detectedInAIChat(first.keyID))
        XCTAssertTrue(drawer.detectedInAIChat(first.keyID))
        let checkpoint = defaults.data(forKey: "case.history.position.codex")
        try append(record(), to: file)
        try await eventually { defaults.data(forKey: "case.history.position.codex") != checkpoint }
        XCTAssertNil(check.notice)
        XCTAssertEqual(check.notifications, [first])
        drawer.lock()
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.notifications.isEmpty)
        XCTAssertEqual(stubs.unlockCount, 3)
        XCTAssertEqual(stubs.idle.count, 3)
        XCTAssertEqual(stubs.loads, 1)
    }

    @MainActor
    func testRotationRetiresOldFindingAndOneBatchProducesOneNotice() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        try (record() + record()).write(to: file)
        let check = CaseHistoryCheck(home: home, defaults: try temporaryDefaults(), launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal, literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let vm = stubs.model(service)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let notice = try XCTUnwrap(check.notice?.id)
        XCTAssertEqual(check.notifications.count, 2)
        let visible = try XCTUnwrap(stubs.payload.values.firstIndex { $0.secretID == check.notice?.keyID })
        stubs.allowChanges = true
        try service.mutate { $0.values[1 - visible].value = "rotated-demo-value" }
        XCTAssertEqual(check.notifications.count, 1)
        XCTAssertEqual(check.notice?.id, notice)
        try service.mutate { $0.values[visible].value = "second-rotation" }
        XCTAssertTrue(check.notifications.isEmpty)
        XCTAssertNil(check.notice)
        try append(record(), to: file)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(check.notice)
        let line = #"{"type":"event_msg","payload":{"type":"agent_message","message":"rotated-demo-value"}}"#
        try append(stamped(line), to: file)
        try await eventually { check.notice != nil }
        XCTAssertEqual(check.notifications.count, 1)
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
            let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: pass == 1 ? Date(timeIntervalSinceNow: -30) : Date(), interval: .milliseconds(20))
            let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
            try service.loadIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertNil(check.notice)
            XCTAssertTrue(check.notifications.isEmpty)
            let vm = stubs.model(service)
            try await vm.unlock()
            if pass == 1 { try await eventually { check.notice != nil } }
            else { try await Task.sleep(for: .milliseconds(100)) }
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
    func testCaseProtectPersistsOnlyOnThisMacAndCanResumeWhileLocked() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let settings = CaseProtectSettings(defaults: defaults)
        XCTAssertTrue(settings.isEnabled)
        XCTAssertFalse(SettingsSyncItem.syncsPreference(CaseProtectSettings.key))
        XCTAssertNil(ConfigBackupRegistry.entries[CaseProtectSettings.key])
        settings.isEnabled = false
        let now = Date()
        let restored = CaseProtectSettings(defaults: defaults, now: { now.addingTimeInterval(-10) })
        XCTAssertFalse(restored.isEnabled)
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: now.addingTimeInterval(-60),
                                     interval: .milliseconds(20), settings: restored)
        let stubs = Stubs(payload: payload([literal]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let file = try history(home)
        let claude = try history(home, source: .claude)
        try record(at: now.addingTimeInterval(-20)).write(to: file)
        restored.isEnabled = true
        XCTAssertTrue(CaseProtectSettings(defaults: defaults).isEnabled)
        try stamped("{\"type\":\"user\",\"message\":{\"content\":\"\(literal)\"}}", at: now).write(to: claude)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(vm.isUnlocked)
        XCTAssertEqual(stubs.loads, 0)
        XCTAssertEqual(stubs.unlockCount, 0)
        XCTAssertTrue(stubs.idle.isEmpty)
        XCTAssertNil(defaults.data(forKey: "case.history.position.claude"))
        try await vm.unlock()
        try await eventually { check.notice != nil }
        XCTAssertEqual(check.notifications.map(\.source), [.claude])
        XCTAssertEqual(check.notice?.source, .claude)
        vm.lock()
    }

    @MainActor
    func testCaseProtectStopsBothSourcesAndPreservesDeliveredNotifyRowsThroughLock() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let now = Date()
        let settings = CaseProtectSettings(defaults: defaults, now: { now.addingTimeInterval(-10) })
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: now.addingTimeInterval(-60),
                                     interval: .milliseconds(20), settings: settings)
        let codexValue = "Codex-Demo-000002"
        let claudeValue = "Claude-Demo-000003"
        let stubs = Stubs(payload: payload([literal, codexValue, claudeValue]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let hub = LocalNotificationHub(directory: home, caseCheck: check) { _ in XCTFail("No ordinary popup") }
        let file = try history(home)
        let claude = try history(home, source: .claude)
        let message = "{\"type\":\"user\",\"message\":{\"content\":\"\(claudeValue)\"}}"
        try record(at: now.addingTimeInterval(-40)).write(to: file)
        try await vm.unlock()
        try await eventually { check.notice != nil }
        let previous = hub.caseEntries
        XCTAssertEqual(previous.count, 1)
        let cursor = defaults.data(forKey: "case.history.position.codex")
        settings.isEnabled = false
        XCTAssertNil(check.notice)
        XCTAssertEqual(hub.caseEntries, previous)
        XCTAssertTrue(vm.isUnlocked)
        XCTAssertEqual(stubs.idle.count, 1)
        try append(record(value: codexValue, at: now.addingTimeInterval(-30)), to: file)
        try stamped(message, at: now.addingTimeInterval(-20)).write(to: claude)
        stubs.idle[0]()
        XCTAssertFalse(vm.isUnlocked)
        XCTAssertTrue(hub.caseEntries.isEmpty)
        try await vm.unlock()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(hub.caseEntries, previous)
        XCTAssertNil(check.notice)
        XCTAssertEqual(defaults.data(forKey: "case.history.position.codex"), cursor)
        XCTAssertNil(defaults.data(forKey: "case.history.position.claude"))

        settings.isEnabled = true
        try await eventually { defaults.data(forKey: "case.history.position.claude") != nil }
        XCTAssertEqual(hub.caseEntries, previous)
        XCTAssertNil(check.notice)
        let resumed = defaults.data(forKey: "case.history.position.codex")
        try append(record(at: now), to: file)
        try await eventually { defaults.data(forKey: "case.history.position.codex") != resumed }
        XCTAssertEqual(hub.caseEntries, previous)
        XCTAssertNil(check.notice)
        try append(record(value: codexValue, at: now), to: file)
        try await eventually { check.notice?.source == .codex }
        check.finishedPresenting(try XCTUnwrap(check.notice?.id))
        try append(stamped(message, at: now), to: claude)
        try await eventually { check.notice?.source == .claude }
        check.finishedPresenting(try XCTUnwrap(check.notice?.id))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(check.notice)
        XCTAssertEqual(hub.caseEntries.count, 3)
        XCTAssertEqual(stubs.loads, 1)
        XCTAssertEqual(stubs.unlockCount, 2)
        XCTAssertEqual(stubs.idle.count, 2)
        vm.lock()
    }

    @MainActor
    func testCaseProtectRapidOffOnRejectsThePreviousPass() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let now = Date()
        let settings = CaseProtectSettings(defaults: defaults, now: { now.addingTimeInterval(-10) })
        let check = CaseHistoryCheck(home: home, defaults: defaults, launchedAt: now.addingTimeInterval(-60),
                                     interval: .milliseconds(20), settings: settings)
        let stubs = Stubs(payload: payload([literal]))
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        let file = try history(home)
        try record(at: now.addingTimeInterval(-20)).write(to: file)
        try await vm.unlock()
        // Cancel before yielding the main actor to the first pass, then resume immediately.
        settings.isEnabled = false
        settings.isEnabled = true
        try await eventually { defaults.data(forKey: "case.history.position.codex") != nil }
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.notifications.isEmpty)
        try append(record(at: now), to: file)
        try await eventually { check.notice != nil }
        XCTAssertEqual(check.notifications.count, 1)
        XCTAssertEqual(stubs.idle.count, 1)
        vm.lock()
    }

    @MainActor
    func testDetectedRowInCaseWithShortAndTruncatedNames() async throws {
        let home = try temporaryHome()
        let check = CaseHistoryCheck(home: home, defaults: try temporaryDefaults(),
                                     launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        var vault = payload([literal, "Demo-Unmarked-000002", "Demo-Long-000003"])
        vault.secrets[0].name = "API_KEY"
        vault.secrets[1].name = "DATABASE_URL"
        vault.secrets[2].name = "DEMO_SHOP_" + String(repeating: "BACKEND_", count: 5) + "TOKEN"
        vault.secrets[2].description = "Demo Shop"
        let stubs = Stubs(payload: vault)
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        try (record() + record(value: vault.values[2].value)).write(to: history(home))
        try await vm.unlock()
        defer { vm.lock() }
        try await eventually { check.detectedKeyIDs.count == 2 }
        XCTAssertTrue(vm.detectedInAIChat(vault.secrets[0].id))
        XCTAssertFalse(vm.detectedInAIChat(vault.secrets[1].id))
        XCTAssertTrue(vm.detectedInAIChat(vault.secrets[2].id))
        let island = IslandCaseVaultPanel(viewModel: vm)
            .frame(width: 310, height: IslandCaseVaultStyle.panelHeight)
            .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 18))
            .padding(20)
            .background(Color(white: 0.18))
        try FeaturesFixture.render(island, size: NSSize(width: 350, height: 360), dark: true,
                                   to: FeaturesFixture.renderDirectory?.appendingPathComponent("case-island.png"))
        for dark in [false, true] {
            let card = IslandCaseVaultPanel(viewModel: vm)
                .settingsIslandPreview()
                .frame(width: 310, height: IslandCaseVaultStyle.panelHeight)
                .padding(14)
                .background(MacSettingsTheme.bgCard, in: RoundedRectangle(cornerRadius: 14))
                .padding(6)
                .background(MacSettingsTheme.bgContent)
            let output = FeaturesFixture.renderDirectory?.appendingPathComponent("case-detected-\(dark ? "dark" : "light").png")
            try FeaturesFixture.render(card, size: NSSize(width: 350, height: 360), dark: dark, to: output)
        }
    }

    @MainActor
    func testDeletingProjectThroughBrokerWhileLockedRemovesItsLocalMarks() async throws {
        let home = try temporaryHome()
        let defaults = try temporaryDefaults()
        let check = CaseHistoryCheck(home: home, defaults: defaults,
                                     launchedAt: Date(timeIntervalSinceNow: -30), interval: .milliseconds(20))
        let stubs = Stubs(payload: payload([literal, literal]))
        let service = CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check)
        let vm = stubs.model(service)
        try await vm.unlock()
        stubs.allowChanges = true
        let project = try vm.createProject(name: "Temporary", description: "")
        let deleted = stubs.payload.secrets[0].id
        let retained = stubs.payload.secrets[1].id
        try vm.moveSecret(deleted, toProject: project)
        try record().write(to: history(home))
        try await eventually { check.notifications.count == 2 }
        vm.lock()
        try service.deleteProjects([project])
        XCTAssertNil(check.notice)
        XCTAssertTrue(check.notifications.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: CaseHistoryCheck.detectedIDsKey), [retained.uuidString])
        try await vm.unlock()
        XCTAssertFalse(vm.detectedInAIChat(deleted))
        XCTAssertTrue(vm.detectedInAIChat(retained))
        XCTAssertEqual(check.notifications.map(\.keyID), [retained])
        vm.lock()
    }

    #if WHYTAP_OWNER_CASE_JOURNAL
    @MainActor
    func testOwnerCaseJournalCopyCatchesUpAndLinksOnlyTheShownBanner() async throws {
        let home = try temporaryHome(), defaults = try temporaryDefaults()
        let file = try history(home)
        let output = home.appendingPathComponent("events.jsonl")
        XCTAssertEqual(chmod(home.path, 0o700), 0)
        let log = OwnerCaseLog(directory: home)
        let check = CaseHistoryCheck(home: home, defaults: defaults,
                                     launchedAt: Date(timeIntervalSinceNow: -3600), interval: .seconds(3600))
        XCTAssertNil(check.ownerLog)
        check.ownerLog = log
        let stubs = Stubs(payload: payload([literal, literal, "Copy-Another-Fixture"]))
        stubs.expectedCopy = "Copy-Another-Fixture"
        stubs.allowChanges = true
        let vm = stubs.model(CaseVaultService(store: stubs, keyProvider: stubs, historyCheck: check))
        try record(value: "nothing").write(to: file)
        try await vm.unlock()
        defer { vm.lock() }
        let checkpoint = "case.history.position.codex"
        try await eventually { defaults.data(forKey: checkpoint) != nil }
        let baseline = defaults.data(forKey: checkpoint)
        let copied = stubs.payload.secrets[2].id
        try append(record(value: "unrelated output"), to: file)
        try vm.copySecret(copied)
        try await eventually { defaults.data(forKey: checkpoint) != baseline }
        let before = defaults.data(forKey: checkpoint)
        log.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))

        let written = Date(timeIntervalSinceNow: -1200)
        let note = #"{"type":"event_msg","payload":{"type":"exec_command_end","stdout":"sensitive-output Fake:7d3a-Z9/Key"}}"#
        try append(stamped(note, at: written), to: file)
        try vm.copySecret(copied)
        try await eventually { check.notice != nil }
        let banner = try XCTUnwrap(check.notice)
        XCTAssertNotEqual(banner.keyID, copied)
        XCTAssertNotEqual(before, defaults.data(forKey: checkpoint))
        XCTAssertEqual(check.notifications.count, 2)
        check.bannerPresented(UUID(), waitedForSpace: false)
        check.bannerPresented(banner.id, waitedForSpace: true)
        check.finishedPresenting(banner.id)
        check.bannerPresented(banner.id, waitedForSpace: false)
        log.flush()
        let text = try String(contentsOf: output, encoding: .utf8)
        let rows = try text.split(separator: "\n").map { line in
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        XCTAssertEqual(rows.count, 2)
        let found = try XCTUnwrap(rows.first), shown = try XCTUnwrap(rows.last)
        XCTAssertEqual(Set(found.keys), ["event", "at", "notice", "trigger", "copiedSameKey",
                                         "source", "origin", "scanAt", "newKeys", "sameValueKeys"])
        XCTAssertEqual(Set(shown.keys), ["event", "at", "notice", "waitedForSpace"])
        let decoded = try JSONSerialization.data(withJSONObject: rows, options: .withoutEscapingSlashes)
        let metadata = String(decoding: decoded, as: UTF8.self)
        let forbidden = [literal, "sensitive-output", "Copy-Another-Fixture", "FAKE_KEY", "General", "fixture", home.path]
            + stubs.payload.secrets.map { $0.id.uuidString }
        for value in forbidden { XCTAssertFalse(metadata.contains(value)) }
        XCTAssertEqual(found["event"] as? String, "detected")
        XCTAssertEqual(found["notice"] as? String, banner.id.uuidString)
        XCTAssertEqual(found["trigger"] as? String, "copy")
        XCTAssertEqual(found["copiedSameKey"] as? Bool, false)
        XCTAssertEqual(found["source"] as? String, "codex")
        XCTAssertEqual(found["sameValueKeys"] as? Int, 2)
        XCTAssertEqual(found["newKeys"] as? Int, 2)
        let origin = try XCTUnwrap(found["origin"] as? [String: Any])
        XCTAssertEqual(Set(origin.keys), ["at", "clock", "field"])
        XCTAssertEqual(origin["field"] as? String, "toolOutput")
        XCTAssertEqual(origin["clock"] as? String, "record")
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let original = try format.parse(XCTUnwrap(origin["at"] as? String))
        XCTAssertEqual(original.timeIntervalSince(written), 0, accuracy: 0.002)
        let scan = try format.parse(XCTUnwrap(found["scanAt"] as? String))
        let detected = try format.parse(XCTUnwrap(found["at"] as? String))
        XCTAssertGreaterThan(scan.timeIntervalSince(original), 1190)
        XCTAssertGreaterThanOrEqual(detected, scan)
        XCTAssertEqual(shown["event"] as? String, "shown")
        XCTAssertEqual(shown["notice"] as? String, banner.id.uuidString)
        XCTAssertEqual(shown["waitedForSpace"] as? Bool, true)
        XCTAssertGreaterThanOrEqual(try format.parse(XCTUnwrap(shown["at"] as? String)), detected)
    }

    @MainActor
    func testOwnerCaseJournalSeparatesUnlockPollAndCancelledPresentation() async throws {
        let home = try temporaryHome()
        let file = try history(home)
        XCTAssertEqual(chmod(home.path, 0o700), 0)
        let log = OwnerCaseLog(directory: home)
        let check = CaseHistoryCheck(home: home, launchedAt: Date(timeIntervalSinceNow: -60), interval: .milliseconds(20))
        check.ownerLog = log
        let other = "Second-Fixture-Example"
        let session = UUID(), vault = payload([literal, other])
        try record().write(to: file)
        check.unlocked(session, payload: vault)
        try await eventually { check.notice != nil }
        check.finishedPresenting(try XCTUnwrap(check.notice?.id))
        try append(record(value: other), to: file)
        try await eventually { check.notice != nil }
        let second = try XCTUnwrap(check.notice?.id)
        check.locked(session)
        check.bannerPresented(second, waitedForSpace: true)
        log.flush()
        let rows = try Data(contentsOf: home.appendingPathComponent("events.jsonl")).split(separator: 10).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        XCTAssertEqual(rows.map { $0["trigger"] as? String }, ["unlock", "poll"])
        XCTAssertTrue(rows.allSatisfy { $0["event"] as? String == "detected" && $0["copiedSameKey"] == nil })
    }
    #endif

    @MainActor
    private func renderNotify(_ hub: LocalNotificationHub, home: URL, defaults: UserDefaults, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["EXODIA_CASE_PROOF_DIR"] else { return }
        let directory = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        ProviderBrandIconAsset.setResourceDirectoryForTesting(root.appendingPathComponent("Resources/UsefulLinkIcons"))
        defer { ProviderBrandIconAsset.setResourceDirectoryForTesting(nil) }
        let view = NotifyHoverPanel(hub: hub, supervisor: NotifyScriptSupervisor(directory: home, hub: hub),
            meetingNotifications: MeetingReadyNotifications(defaults: defaults, hub: hub), onBack: {})
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).background(Color.black))
        host.frame = NSRect(x: 0, y: 0, width: 312, height: 235)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent(name + ".png"))
        XCTAssertFalse(window.isVisible)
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
        let dir = home.appendingPathComponent(source == .codex ? ".codex/sessions" : ".claude/projects").appendingPathComponent(source == .codex ? "2026/12/01" : "-temp")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(source == .codex ? "rollout-fixture.jsonl" : "fixture.jsonl")
    }

    private func append(_ data: Data, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func stamped(_ body: String, at time: Date = Date()) -> Data {
        let stamp = time.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return Data("{\"timestamp\":\"\(stamp)\",\(body.dropFirst())\n".utf8)
    }

    private func record(value: String? = nil, at time: Date = Date()) -> Data {
        stamped("{\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"message\":\"\(value ?? literal)\"}}", at: time)
    }

    private func reader(_ home: URL) -> CaseHistoryReader {
        CaseHistoryReader(home: home, source: .codex, matcher: CaseHistoryMatcher(payload([literal])),
                          launchedAt: Date(timeIntervalSinceNow: -30))
    }

    private func matches(_ line: String, _ source: CaseHistorySource, values: [String]? = nil) -> Int {
        guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return 0 }
        var ids: Set<UUID> = []
        CaseHistoryMatcher(payload(values ?? [literal])).inspect(record, from: source) { key, _ in ids.insert(key) }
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
    var failSave = false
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
        if failSave { throw CocoaError(.fileWriteUnknown) }
        self.payload = payload
    }
    func reset() throws { XCTFail("Unexpected reset") }
    var expectedCopy: String?
    func writeString(_ value: String) {
        guard let expectedCopy else { return XCTFail("Unexpected copy") }
        XCTAssertEqual(value, expectedCopy)
    }
}
