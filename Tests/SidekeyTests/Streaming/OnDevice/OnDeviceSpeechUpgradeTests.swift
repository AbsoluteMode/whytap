import FluidAudio
import XCTest
@testable import Sidekey

@MainActor
final class OnDeviceSpeechUpgradeTests: XCTestCase {
    private typealias Store = OnDeviceSpeechModelStore

    private actor Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var opened = false
        func wait() async {
            if !opened { await withCheckedContinuation { waiter = $0 } }
        }
        func open() { opened = true; waiter?.resume(); waiter = nil }
    }

    private func root(legacy: Bool = true) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        if legacy { try Self.writePackage(Store.modelDirectory(.parakeetTdtV3, root: directory)) }
        return directory
    }

    private nonisolated static func writePackage(_ directory: URL) throws {
        for name in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] {
            let bundle = directory.appendingPathComponent(name + ".mlmodelc")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            for file in ["coremldata.bin", "model.mil"] {
                try Data("{}".utf8).write(to: bundle.appendingPathComponent(file))
            }
        }
        try Data("{}".utf8).write(to: directory.appendingPathComponent("parakeet_vocab.json"))
    }

    private func makeStore(_ root: URL,
                           download: @escaping Store.DownloadFiles = { path, _, _ in try OnDeviceSpeechUpgradeTests.writePackage(path) },
                           discard: @escaping Store.DiscardModel = Store.defaultDiscard,
                           load: @escaping Store.LoadModel = { _, _ in AsrManager() }) -> Store {
        Store(model: .preferred(in: root), rootDirectory: root,
              history: OnDeviceModelPreparationTests.MemoryHistory(),
              downloadFiles: download, discardModel: discard, loadModel: load)
    }

    func test_settings_keep_remove_available_while_updating_a_working_v3() {
        let card = OnDeviceSpeechCard.Presentation(.ready, model: .parakeetTdtV3, upgrading: true)
        XCTAssertTrue(card.title.contains("v3"))
        XCTAssertTrue(card.detail.contains("Updating to Parakeet Ultra"))
        XCTAssertEqual(card.action, "Remove")
        let done = OnDeviceSpeechCard.Presentation(.ready, model: .parakeetUltra, upgrading: true)
        XCTAssertFalse(done.detail.contains("Updating"))
        XCTAssertTrue(done.title.contains("Ultra"))
    }

    func test_no_background_download_on_a_clean_mac_or_when_ultra_is_installed() async throws {
        let dir = try root(legacy: false)
        for installed in [false, true] {
            if installed { try Self.writePackage(Store.modelDirectory(.parakeetUltra, root: dir)) }
            let store = makeStore(dir, download: { _, _, _ in XCTFail("unexpected network request") })
            let changed = await store.upgradeLegacyModelIfNeeded()
            XCTAssertFalse(changed)
        }
    }

    func test_upgrade_keeps_v3_ready_until_a_stream_and_an_active_decode_both_end() async throws {
        let dir = try root()
        let prepared = expectation(description: "Ultra loaded")
        let old = AsrManager(), new = AsrManager()
        let store = makeStore(dir, load: { _, model in
            if model == .parakeetTdtV3 { return old }
            prepared.fulfill()
            return new
        })
        let adapter = OnDeviceStreamingAdapter(feature: .meetings, livePartials: false, readiness: .ready,
                                               decoder: ParakeetSpeechDecoder(store: store))
        let stream = try await adapter.open(language: "ru", terms: [])
        let job = Task { await store.upgradeLegacyModelIfNeeded() }
        await fulfillment(of: [prepared], timeout: 3)
        XCTAssertFalse(store.snapshot.isDownloading)
        XCTAssertEqual(store.snapshot.model, .parakeetTdtV3)
        XCTAssertEqual(OnDeviceSpeechModel.preferred(in: dir), .parakeetTdtV3)
        let decoder = try await store.acquire()
        XCTAssertTrue(decoder === old)
        await stream.close()
        XCTAssertEqual(store.snapshot.model, .parakeetTdtV3)
        await store.release()
        let changed = await job.value
        XCTAssertTrue(changed)
        let active = try await store.acquire()
        XCTAssertTrue(active === new)
        await store.release()
        XCTAssertEqual(store.snapshot.model, .parakeetUltra)
        XCTAssertEqual(OnDeviceSpeechModel.preferred(in: dir), .parakeetUltra)
        try await store.delete()
        XCTAssertFalse(Store.modelFilesExist(.parakeetTdtV3, root: dir))
        XCTAssertFalse(Store.modelFilesExist(.parakeetUltra, root: dir))
    }

    func test_network_failure_incomplete_download_and_compile_failure_leave_v3_usable() async throws {
        let dir = try root()
        for failure in ["offline", "incomplete", "compile"] {
            let store = makeStore(dir, download: { path, _, _ in
                if failure == "offline" { throw URLError(.notConnectedToInternet) }
                if failure == "compile" { try Self.writePackage(path) }
            }, load: { _, model in
                if model == .parakeetUltra { throw OnDeviceSpeechError.modelLoadFailed }
                return AsrManager()
            })
            let old = try await store.acquire()
            await store.release()
            let changed = await store.upgradeLegacyModelIfNeeded()
            XCTAssertFalse(changed)
            XCTAssertFalse(store.snapshot.isDownloading)
            let current = try await store.acquire()
            XCTAssertTrue(current === old)
            await store.release()
            XCTAssertEqual(OnDeviceSpeechModel.preferred(in: dir), .parakeetTdtV3)
        }
        let relaunched = makeStore(dir)
        let retried = await relaunched.upgradeLegacyModelIfNeeded()
        XCTAssertTrue(retried)
    }

    func test_relaunch_during_compilation_revalidates_ultra_without_network() async throws {
        let dir = try root()
        let target = Store.modelDirectory(.parakeetUltra, root: dir)
        try Self.writePackage(target)
        try Data().write(to: target.appendingPathComponent(".pending-upgrade"))
        XCTAssertEqual(OnDeviceSpeechModel.preferred(in: dir), .parakeetTdtV3)
        let store = makeStore(dir, download: { _, _, _ in XCTFail("should resume locally") })
        let changed = await store.upgradeLegacyModelIfNeeded()
        XCTAssertTrue(changed)
        XCTAssertEqual(OnDeviceSpeechModel.preferred(in: dir), .parakeetUltra)
    }

    func test_remove_cancels_both_download_and_late_core_ml_success() async throws {
        for duringDownload in [true, false] {
            let dir = try root()
            let gate = Gate()
            let waiting = expectation(description: "upgrade started")
            let late = AsrManager()
            let discarded = expectation(description: "only the late Ultra manager is released")
            discarded.isInverted = duringDownload
            let store = makeStore(dir, download: { path, _, _ in
                if duringDownload { waiting.fulfill(); await gate.wait() }
                try Self.writePackage(path)
            }, discard: { manager in
                XCTAssertTrue(manager === late)
                await manager.cleanup()
                discarded.fulfill()
            }, load: { _, _ in
                waiting.fulfill()
                await gate.wait()
                return late
            })
            let job = Task { await store.upgradeLegacyModelIfNeeded() }
            await fulfillment(of: [waiting], timeout: 3)
            try await store.delete()
            await gate.open()
            let changed = await job.value
            await fulfillment(of: [discarded], timeout: duringDownload ? 0.05 : 1)
            XCTAssertFalse(changed)
            let status = await store.status()
            XCTAssertEqual(status, .notDownloaded)
            XCTAssertFalse(Store.modelFilesExist(.parakeetTdtV3, root: dir))
            XCTAssertFalse(Store.modelFilesExist(.parakeetUltra, root: dir))
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".ultra-update").path))
        }
    }
}
