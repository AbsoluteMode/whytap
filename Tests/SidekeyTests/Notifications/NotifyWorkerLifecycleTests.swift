import Darwin
import XCTest
@testable import Sidekey

@MainActor
final class NotifyWorkerLifecycleTests: XCTestCase {
    private func source(_ id: String, writes: Bool) -> NotifyScript {
        // This fixture deliberately needs the guard's entire TERM grace period.
        let output = writes ? #"echo '{"title":"Ready","id":"ready"}';"# : ""
        let command = """
            trap '' TERM
            echo $$ >> "$WHYTAP_NOTIFY_DIRECTORY/$WHYTAP_NOTIFY_SOURCE.pids"
            while true; do \(output) /bin/sleep 0.05; done
            """
        return NotifyScript(id: id, name: id, command: ["/bin/sh", "-c", command])
    }

    private func install(_ scripts: [NotifyScript], in root: URL) throws {
        let registry = root.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        for script in scripts {
            try JSONEncoder().encode(script).write(to: registry.appendingPathComponent(script.id + ".json"), options: .atomic)
        }
    }

    private func pids(_ id: String, in root: URL) -> [pid_t] {
        let text = try? String(contentsOf: root.appendingPathComponent(id + ".pids"), encoding: .utf8)
        return (text ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }

    private func waitUntil(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Worker state did not settle", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testStoppingDoesNotBlockTheMainQueue() async throws {
        for (count, writes, all) in [(1, false, true), (1, true, false), (3, false, false), (3, true, true), (3, true, false)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let scripts = (0..<count).map { source("worker\($0)", writes: writes) }
            try install(scripts, in: root)
            let hub = LocalNotificationHub(directory: root)
            let supervisor = NotifyScriptSupervisor(directory: root, hub: hub)
            supervisor.start()
            defer { supervisor.stop() }
            try await waitUntil {
                scripts.allSatisfy { self.pids($0.id, in: root).count == 1 } && (!writes || hub.history.count == count)
            }
            let groups = try scripts.map { getpgid(try XCTUnwrap(pids($0.id, in: root).first)) }
            XCTAssertTrue(groups.allSatisfy { $0 > 1 })
            let start = DispatchTime.now()
            let delay: Double = await withCheckedContinuation { pending in
                DispatchQueue.main.async {
                    pending.resume(returning: Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
                }
                if all { supervisor.stop() } else { supervisor.reconcile([]) }
            }
            XCTAssertLessThan(delay, 500)
            try await waitUntil { groups.allSatisfy { $0 > 1 && kill(-$0, 0) == -1 && errno == ESRCH } }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
            print("Notify main queue delay, count \(count), writing \(writes), stop all \(all): \(delay) ms, groups gone \(elapsed) ms")
        }
    }

    func testRapidReplacementWaitsForOldGroupAndRejectsItsFinalOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = NotifyScript(id: "source", name: "Old", command: ["/bin/sh", "-c", """
            trap 'echo "{\\"title\\":\\"Late\\",\\"id\\":\\"late\\"}"; /bin/sleep 0.3; exit 0' TERM
            echo $$ > "$WHYTAP_NOTIFY_DIRECTORY/source.pids"
            while true; do /bin/sleep 0.05; done
            """])
        try install([old], in: root)
        let hub = LocalNotificationHub(directory: root)
        let supervisor = NotifyScriptSupervisor(directory: root, hub: hub)
        supervisor.start()
        defer { supervisor.stop() }
        try await waitUntil { self.pids("source", in: root).count == 1 }
        let oldGroup = getpgid(try XCTUnwrap(pids("source", in: root).first))
        XCTAssertGreaterThan(oldGroup, 1)
        let intermediate = NotifyScript(id: "source", name: "Unused", command: ["/bin/echo", #"{"id":"unused"}"#])
        let latest = NotifyScript(id: "source", name: "Latest", command: ["/bin/sh", "-c", """
            read old < "$WHYTAP_NOTIFY_DIRECTORY/source.pids"
            if kill -0 "$old" 2>/dev/null; then echo '{"id":"overlap"}'; fi
            echo $$ > "$WHYTAP_NOTIFY_DIRECTORY/latest.pids"
            printf '{"id":"latest"}'
            """])
        let start = DispatchTime.now()
        supervisor.setEnabled(false, id: old.id)
        supervisor.setEnabled(true, id: old.id)
        supervisor.reconcile([intermediate])
        try install([latest], in: root)
        supervisor.reconcile([latest])
        try await waitUntil { self.pids("latest", in: root).count == 1 }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        if oldGroup > 1 { XCTAssertEqual(kill(-oldGroup, 0), -1) }
        print("Notify rapid replacement, old group gone and new script started \(elapsed) ms")
        try await waitUntil { hub.history.contains { $0.id == "source:latest" } }
        XCTAssertEqual(hub.history.map(\.id), ["source:latest"])
        XCTAssertEqual(hub.current?.title, "Latest")
        supervisor.remove(id: old.id)
        XCTAssertNil(hub.current)
        XCTAssertEqual(hub.history.count, 1)
    }

    func testSleepWakeAndImmediateRestartKeepOneWorkerAndHonorDisabledManifest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = source("sleep", writes: true)
        try install([script], in: root)
        let hub = LocalNotificationHub(directory: root)
        let supervisor = NotifyScriptSupervisor(directory: root, hub: hub)
        supervisor.start()
        defer { supervisor.stop() }
        try await waitUntil { hub.current != nil }
        for count in 1...3 {
            let pid = try XCTUnwrap(pids(script.id, in: root).last)
            let group = getpgid(pid)
            XCTAssertGreaterThan(group, 1)
            let start = DispatchTime.now()
            if count == 2 {
                supervisor.stop()
                supervisor.start()
            } else {
                supervisor.suspendWorkers()
                supervisor.suspendWorkers()
                if count == 3 { supervisor.setEnabled(false, id: script.id) }
                supervisor.resumeWorkers()
                supervisor.resumeWorkers()
            }
            XCTAssertNil(hub.current)
            try await waitUntil { group > 1 && kill(-group, 0) == -1 && errno == ESRCH }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
            if count < 3 {
                try await waitUntil { self.pids(script.id, in: root).count == count + 1 }
            }
            let settled = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
            print("Notify lifecycle \(count), TERM-ignoring group gone \(elapsed) ms, settled \(settled) ms")
        }
        XCTAssertEqual(pids(script.id, in: root).count, 3)
        XCTAssertEqual(supervisor.sources.first?.script.enabled, false)
        XCTAssertEqual(hub.history.map(\.id), ["sleep:ready"])
        XCTAssertNil(hub.current)
    }

    func testCancelledSourceCannotPersistOrAnnounceItsPendingEvent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = LocalNotificationHub(directory: root) { _ in XCTFail("A stale event played a sound") }
        let lifetime = NotifySourceLifetime()
        let item = try LocalNotificationEvent.make(NotifyPayload(id: "late"), script: source("stale", writes: false))
        let delivery = Task { await hub.receive(item, lifetime: lifetime) }
        lifetime.cancel()
        let accepted = await delivery.value
        XCTAssertFalse(accepted)
        XCTAssertNil(hub.current)
        XCTAssertNil(hub.error)
        XCTAssertTrue(hub.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("history.json").path))
    }

    func testDelayedKillCannotReachTheReplacementOrAnotherSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = source("a", writes: false), b = source("b", writes: false)
        try install([a, b], in: root)
        let supervisor = NotifyScriptSupervisor(directory: root, hub: LocalNotificationHub(directory: root))
        supervisor.start()
        defer { supervisor.stop() }
        try await waitUntil { self.pids("a", in: root).count == 1 && self.pids("b", in: root).count == 1 }
        let firstGroup = getpgid(try XCTUnwrap(pids("a", in: root).first))
        let unchanged = try XCTUnwrap(pids("b", in: root).first)
        let unchangedGroup = getpgid(unchanged)
        supervisor.setEnabled(false, id: a.id)
        supervisor.setEnabled(true, id: a.id)
        try await waitUntil { self.pids("a", in: root).count == 2 }
        let replacement = try XCTUnwrap(pids("a", in: root).last)
        let replacementGroup = getpgid(replacement)
        let groups = [firstGroup, replacementGroup, unchangedGroup]
        XCTAssertTrue(groups.allSatisfy { $0 > 1 })
        XCTAssertEqual(Set(groups).count, 3)
        if firstGroup > 1 { XCTAssertEqual(kill(-firstGroup, 0), -1) }
        // Wait through the previous guard's fallback deadline and the next registry poll.
        try await Task.sleep(for: .milliseconds(1_400))
        XCTAssertEqual(getpgid(replacement), replacementGroup)
        XCTAssertEqual(getpgid(unchanged), unchangedGroup)
        XCTAssertEqual(pids("a", in: root).count, 2)
        XCTAssertEqual(pids("b", in: root), [unchanged])
        supervisor.stop()
        try await waitUntil { groups.allSatisfy { $0 > 1 && kill(-$0, 0) == -1 && errno == ESRCH } }
    }
}
