import XCTest
@testable import Sidekey

final class VoiceMixCoreTests: XCTestCase {
    private func render(_ mix: VoiceMixCore, frames: Int) -> [Float] {
        var out = [Float](repeating: 9, count: frames)
        out.withUnsafeMutableBufferPointer { mix.render(into: $0.baseAddress!, frames: frames) }
        return out
    }

    private func push(_ samples: [Float], original mix: VoiceMixCore) {
        samples.withUnsafeBufferPointer { mix.pushOriginal($0) }
    }

    private func push(_ samples: [Float], translation mix: VoiceMixCore) {
        samples.withUnsafeBufferPointer { mix.pushTranslation($0) }
    }

    func testOriginalIsQuietAndTranslationFull() {
        let mix = VoiceMixCore(sampleRate: 1_000)
        mix.setOriginalLevel(decibels: -20) // x0.1
        push([0.5, 0.5], original: mix)
        push([0.25, 0.25, 0.25], translation: mix)
        let out = render(mix, frames: 4)
        XCTAssertEqual(out[0], 0.05 + 0.25, accuracy: 1e-6)
        XCTAssertEqual(out[1], 0.05 + 0.25, accuracy: 1e-6)
        XCTAssertEqual(out[2], 0.25, accuracy: 1e-6)
        XCTAssertEqual(out[3], 0, accuracy: 1e-6) // nothing left: silence, not stale data
    }

    func testOffSilencesTheOriginal() {
        let mix = VoiceMixCore(sampleRate: 1_000)
        mix.setOriginalLevel(decibels: nil)
        push([0.8, 0.8], original: mix)
        XCTAssertEqual(render(mix, frames: 2), [0, 0])
    }

    func testOriginalNeverLagsMoreThanItsLimit() {
        let mix = VoiceMixCore(sampleRate: 1_000) // limit 150 samples
        mix.setOriginalLevel(decibels: 0)
        push((0..<400).map { Float($0) / 1_000 }, original: mix)
        let out = render(mix, frames: 1)
        // The oldest 250 samples were dropped: playback starts at sample 250.
        XCTAssertEqual(out[0], 0.25, accuracy: 1e-6)
        XCTAssertEqual(mix.droppedSeconds.original, 0.25, accuracy: 1e-9)
    }

    func testTranslationQueuesInOrderAndReportsWhatIsPending() {
        let mix = VoiceMixCore(sampleRate: 1_000)
        mix.setOriginalLevel(decibels: nil)
        push([0.1, 0.2], translation: mix)
        push([0.3], translation: mix)
        XCTAssertEqual(mix.pendingTranslationSeconds, 0.003, accuracy: 1e-9)
        let out = render(mix, frames: 3)
        XCTAssertEqual(out[0], 0.1, accuracy: 1e-6)
        XCTAssertEqual(out[1], 0.2, accuracy: 1e-6)
        XCTAssertEqual(out[2], 0.3, accuracy: 1e-6)
        XCTAssertEqual(mix.pendingTranslationSeconds, 0)
    }

    func testMixIsClipped() {
        let mix = VoiceMixCore(sampleRate: 1_000)
        mix.setOriginalLevel(decibels: 0)
        push([0.9], original: mix)
        push([0.9], translation: mix)
        XCTAssertEqual(render(mix, frames: 1)[0], 1)
    }

    func testClearTranslationDropsTheQueue() {
        let mix = VoiceMixCore(sampleRate: 1_000)
        push([0.5, 0.5], translation: mix)
        mix.clearTranslation()
        XCTAssertEqual(mix.pendingTranslationSeconds, 0)
    }

    func testRingKeepsTheNewestWhenOneWriteIsLargerThanItself() {
        var ring = SampleRing(capacity: 3)
        let dropped = [Float(1), 2, 3, 4, 5].withUnsafeBufferPointer { ring.write($0) }
        XCTAssertEqual(dropped, 2)
        var out = [Float](repeating: 0, count: 3)
        out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: 3, gain: 1) }
        XCTAssertEqual(out, [3, 4, 5])
    }

    func testGainFromDecibels() {
        XCTAssertEqual(VoiceMixCore.gain(decibels: 0), 1, accuracy: 1e-6)
        XCTAssertEqual(VoiceMixCore.gain(decibels: -20), 0.1, accuracy: 1e-6)
        XCTAssertEqual(VoiceMixCore.gain(decibels: nil), 0)
    }

    @MainActor
    func testOffStopAndTextHelpers() {
        XCTAssertNil(VoiceTranslationModel.decibels(VoiceTranslationModel.originalOff))
        XCTAssertEqual(VoiceTranslationModel.decibels(-24), -24)
        let long = String(repeating: "a", count: VoiceTranslationModel.textLimit + 10)
        XCTAssertEqual(VoiceTranslationModel.tail(long).count, VoiceTranslationModel.textLimit)
        XCTAssertTrue(VoiceTranslationModel.message(for: VoiceStartError.missingKey).contains("Google"))
        XCTAssertTrue(VoiceTranslationModel.message(for: SpeechTranslationFailure.refusedKey).contains("Google"))
    }
}
