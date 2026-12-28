import XCTest
@testable import Sidekey

@MainActor
final class OnDevicePreviewActivityTests: XCTestCase {
    private func frame(_ amplitude: Int16, count: Int = 1) -> Data {
        // 20 ms per frame, alternating polarity to keep the mean at zero.
        let samples = (0..<(320 * count)).map { $0.isMultiple(of: 2) ? amplitude : -amplitude }
        return samples.withUnsafeBytes { Data($0) }
    }

    func test_steady_audio_requires_two_unchanged_previews_and_new_words_restore_full_speed() {
        var activity = OnDevicePreviewActivity()
        let background = frame(70, count: 42)
        activity.observe(background)
        activity.decoded(textChanged: false)
        XCTAssertFalse(activity.canDefer)
        activity.observe(background)
        activity.decoded(textChanged: false)
        XCTAssertTrue(activity.canDefer)
        activity.observe(frame(80, count: 42))
        XCTAssertTrue(activity.canDefer)
        activity.decoded(textChanged: true)
        XCTAssertFalse(activity.canDefer)
    }

    func test_one_frame_of_quiet_speech_in_a_pause_or_a_partial_packet_wakes_the_preview() {
        let room = frame(2, count: 6)
        for resumed in [room + frame(3) + room, frame(1), Data([1, 0])] {
            var activity = OnDevicePreviewActivity()
            activity.decoded(textChanged: false)
            activity.observe(room)
            activity.decoded(textChanged: false)
            XCTAssertTrue(activity.canDefer)
            // A PCM16 slice can start at an unaligned address.
            activity.observe((Data([0]) + resumed).dropFirst())
            XCTAssertFalse(activity.canDefer)
        }
    }

    @MainActor
    private final class Decoder: OnDeviceSpeechDecoding {
        private(set) var counts: [Int] = []
        func decode(samples: [Float], language: String?) async throws -> String {
            counts.append(samples.count)
            return counts.count > 3 ? "speech" : ""
        }
    }

    func test_empty_previews_back_off_for_one_stride_then_resume_and_finalize_all_audio() async {
        let audio = CapturingStubAudioSource(captured: Data())
        let decoder = Decoder()
        let session = OnDeviceTranscriptionSession(audioEngine: audio, decoder: decoder, language: nil)
        async let result = session.run()
        let first = frame(2, count: 24)
        let stride = frame(2, count: 40)
        audio.emit(first)
        await assertEventually("first preview at 480 ms") { decoder.counts.count == 1 }
        audio.emit(stride)
        await assertEventually("second preview at full cadence") { decoder.counts.count == 2 }

        audio.emit(stride)
        await assertEventually("pending quiet audio captured") {
            session.capturedAudioPCM16().count == first.count + stride.count * 2
        }
        audio.emit(stride)
        await assertEventually("one preview after 1.6 s on a steady background") { decoder.counts.count == 3 }
        audio.emit(stride)
        await assertEventually("next quiet audio captured") {
            session.capturedAudioPCM16().count == first.count + stride.count * 4
        }
        let voice = frame(3)
        audio.emit(voice)
        await assertEventually("speech wakes a deferred preview") { decoder.counts.count == 4 }

        await session.stop()
        audio.emit(voice)
        audio.stop()
        let outcome = await result
        XCTAssertEqual(outcome, .transcript("speech"))
        XCTAssertEqual(decoder.counts, [7_680, 20_480, 46_080, 59_200, 59_520])
        XCTAssertEqual(session.capturedAudioPCM16(), first + stride + stride + stride + stride + voice + voice)
    }
}
