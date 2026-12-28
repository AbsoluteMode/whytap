import XCTest
@testable import Sidekey

/// Opt-in local comparison. Supply synthetic 16 kHz mono PCM16 WAVs in a
/// scratch folder, plus pre-fetched Core ML packages under its models/.
/// Never touches the installed model, microphone, user history or network.
@MainActor
final class OnDeviceComparisonTests: XCTestCase {
    func test_local_replay() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_ASR_REPLAY"], !path.isEmpty else {
            throw XCTSkip("Set WHYTAP_ASR_REPLAY to a synthetic speech fixture folder")
        }
        let root = URL(fileURLWithPath: path)
        let models = root.appendingPathComponent("models")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty)
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let versions: [OnDeviceSpeechModel] = ProcessInfo.processInfo.environment["WHYTAP_GIGAAM_REPLAY"] == "1"
            ? [.gigaAMV4] : [.parakeetTdtV3, .parakeetUltra]
        for version in versions {
            XCTAssertTrue(OnDeviceSpeechModelStore.modelFilesExist(version, root: models))
            let history = UserDefaultsPreparationHistory(defaults: prefs) { version }
            let store = OnDeviceSpeechModelStore(model: version, rootDirectory: models, history: history)
            let start = ContinuousClock.now
            let ready = await store.prepare()
            XCTAssertTrue(ready)
            guard ready else { continue }
            print("REPLAY \(version) load \(OnDeviceSpeechModelStore.milliseconds(since: start)) ms")
            let decoder = OnDeviceSpeechDecoder(store: store)
            let batch = OnDeviceBatchTranscriber(readiness: .ready, decoder: decoder)
            for url in files {
                let name = url.deletingPathExtension().lastPathComponent
                let wav = try Data(contentsOf: url)
                let pcm = OnDeviceBatchTranscriber.pcm16(from: wav)
                let lang = name.hasPrefix("en") ? "en" : "ru"
                var times = [Int]()
                var reference = ""
                for iteration in 0...3 {
                    let started = ContinuousClock.now
                    reference = try await batch.transcribe(audio: wav, language: lang)
                    if iteration > 0 { times.append(OnDeviceSpeechModelStore.milliseconds(since: started)) }
                }
                XCTAssertFalse(reference.isEmpty)
                print("REPLAY \(version) \(name) audio \(pcm.count / 32) ms warm \(times) chars \(reference.count)")
                let audio = CapturingStubAudioSource(captured: Data())
                let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: lang)
                var partials = 0
                var first = -1
                let started = ContinuousClock.now
                session.onTranscriptWindow = { _, _ in
                    partials += 1
                    if first == -1 { first = OnDeviceSpeechModelStore.milliseconds(since: started) }
                }
                let task = Task { await session.run() }
                for offset in stride(from: 0, to: pcm.count, by: 3840) {
                    let end = min(offset + 3840, pcm.count)
                    try await Task.sleep(until: started + .microseconds(end * 1000 / 32), clock: .continuous)
                    audio.emit(pcm.subdata(in: offset..<end))
                }
                let stop = ContinuousClock.now
                await session.stop()
                audio.stop()
                let result = await task.value
                let elapsed = OnDeviceSpeechModelStore.milliseconds(since: stop)
                XCTAssertEqual(session.capturedAudioPCM16().count, pcm.count)
                guard case .transcript(let final) = result else { return XCTFail("No final") }
                XCTAssertTrue(final == reference, "Full take should match offline decode")
                print("REPLAY \(version) \(name) first \(first) ms, previews \(partials), stop to final \(elapsed) ms")
            }
        }
    }

    func test_local_migration() async throws {
        guard let path = ProcessInfo.processInfo.environment["WHYTAP_ASR_REPLAY"], !path.isEmpty else {
            throw XCTSkip("Set WHYTAP_ASR_REPLAY to a synthetic speech fixture folder")
        }
        typealias Store = OnDeviceSpeechModelStore
        let fixtures = URL(fileURLWithPath: path)
        let models = fixtures.appendingPathComponent("models")
        let wav = try Data(contentsOf: fixtures.appendingPathComponent("ru.wav"))
        let fm = FileManager.default
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = fm.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        try fm.copyItem(at: Store.modelDirectory(.parakeetTdtV3, root: models),
                        to: Store.modelDirectory(.parakeetTdtV3, root: root))
        let ultra = Store.modelDirectory(.parakeetUltra, root: root)
        let history = UserDefaultsPreparationHistory(defaults: prefs) { .preferred(in: root) }
        let upgradedText: String
        do {
            let store = Store(model: .preferred(in: root), rootDirectory: root, history: history,
                              downloadFiles: { destination, version, progress in
                XCTAssertEqual(version, .parakeetUltra)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: Store.modelDirectory(version, root: models), to: destination)
                progress(1)
            })
            XCTAssertEqual(store.snapshot.model, .parakeetTdtV3)
            let ready = await store.prepare()
            guard ready else { return XCTFail("Could not load v3") }
            let decoder = OnDeviceSpeechDecoder(store: store)
            let batch = OnDeviceBatchTranscriber(readiness: .ready, decoder: decoder)
            let original = try await batch.transcribe(audio: wav, language: "ru")
            XCTAssertFalse(original.isEmpty)

            // Keep the take open across the on-disk rename, including a gap
            // with no inference running. Even a relaunch must still pick v3.
            var pin = await decoder.pinModel()
            async let upgraded = store.upgradeLegacyModelIfNeeded()
            do {
                defer { pin = nil }
                let deadline = ContinuousClock.now + .seconds(60)
                while !fm.fileExists(atPath: ultra.path), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(fm.fileExists(atPath: ultra.path))
                XCTAssertFalse(store.snapshot.isDownloading)
                XCTAssertEqual(OnDeviceSpeechModel.preferred(in: root), .parakeetTdtV3)
                let during = try await batch.transcribe(audio: wav, language: "ru")
                XCTAssertTrue(during == original, "Pinned take must keep decoding with v3")
                XCTAssertEqual(store.snapshot.model, .parakeetTdtV3)
                XCTAssertNotNil(pin)
            }
            let switched = await upgraded
            guard switched else { return XCTFail("Ultra upgrade failed") }
            XCTAssertEqual(store.snapshot.model, .parakeetUltra)
            let loaded = await store.isLoaded()
            XCTAssertTrue(loaded)
            upgradedText = try await batch.transcribe(audio: wav, language: "ru")
            XCTAssertFalse(upgradedText.isEmpty)
        }

        let restarted = Store(model: .preferred(in: root), rootDirectory: root, history: history)
        XCTAssertEqual(restarted.snapshot.model, .parakeetUltra)
        let ready = await restarted.prepare()
        guard ready else { return XCTFail("Could not reload Ultra from disk") }
        let batch = OnDeviceBatchTranscriber(readiness: .ready, decoder: OnDeviceSpeechDecoder(store: restarted))
        let restored = try await batch.transcribe(audio: wav, language: "ru")
        XCTAssertTrue(restored == upgradedText, "Reloaded Ultra must match the in-place upgrade")
    }
}
