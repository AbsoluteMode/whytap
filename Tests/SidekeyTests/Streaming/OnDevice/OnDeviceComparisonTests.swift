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
        for version in OnDeviceSpeechModel.allCases {
            XCTAssertTrue(OnDeviceSpeechModelStore.modelFilesExist(version, root: models))
            let history = UserDefaultsPreparationHistory(defaults: prefs) { version }
            let store = OnDeviceSpeechModelStore(model: version, rootDirectory: models, history: history)
            let start = ContinuousClock.now
            let ready = await store.prepare()
            XCTAssertTrue(ready)
            guard ready else { continue }
            print("REPLAY \(version) load \(OnDeviceSpeechModelStore.milliseconds(since: start)) ms")
            let decoder = ParakeetSpeechDecoder(store: store)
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
}
