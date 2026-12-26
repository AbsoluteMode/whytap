import XCTest
@testable import Sidekey

/// Pure-logic tests for the streaming audio chunker that converts incoming
/// 16 kHz Float32 mono samples into Soniox-shaped PCM16 chunks of a fixed
/// byte budget (~120 ms = 3840 bytes = 1920 Int16 samples).
///
/// The chunker is split out from `StreamingAudioEngine` so it can be unit
/// tested without an `AVAudioEngine` (the engine needs a mic and TCC grant
/// to run inside the test bundle — not viable on CI). The engine wires the
/// tap → converter → this chunker.
final class StreamingAudioChunkerTests: XCTestCase {

    func testStopImmediatelyPublishesBufferedSpeechWithoutWaitingForSilence() {
        var chunker = StreamingAudioChunker()
        XCTAssertTrue(chunker.feed(samples: Array(repeating: 0.1, count: 1600)).isEmpty) // 100 ms
        XCTAssertEqual(chunker.beginRealtimeTail()?.count, 1280 * 2) // 80 ms in one packet
        XCTAssertNil(chunker.beginRealtimeTail())
        XCTAssertNil(chunker.feedTail(samples: Array(repeating: 0.2, count: 319), finishing: false))
        XCTAssertEqual(chunker.feedTail(samples: [0.2], finishing: false)?.count, 640 * 2)
        XCTAssertNil(chunker.drain())
    }

    func testExtendedTailPublishesAtPreviousLimitAndCarriesUnpairedSample() {
        var chunker = StreamingAudioChunker()
        XCTAssertNil(chunker.beginRealtimeTail())
        let early = chunker.feedTail(samples: [1, -1, 0.5], finishing: false, reachedSampleLimit: true)
        XCTAssertEqual(early, Data([255, 127, 1, 128]))
        XCTAssertEqual(chunker.feedTail(samples: [-0.5], finishing: true), Data([255, 63, 1, 192]))
        XCTAssertNil(chunker.drain())
    }

    func testRealtimeTailKeepsEverySampleThroughTheGateAndLateCallbacks() {
        for size in [341, 1360, 1488] {
            for offset in [0, 1, 639, 640, 641, 1279, 1280, 1919] {
                var regular = StreamingAudioChunker()
                var realtime = StreamingAudioChunker()
                let before = (0..<offset).map { Float($0 % 101) / 150 }
                var expected = Data(regular.feed(samples: before).joined())
                var actual = Data(realtime.feed(samples: before).joined())
                if let packet = realtime.beginRealtimeTail() { actual.append(packet) }
                var gate = StreamingFinishGate()
                _ = gate.observe(level: 0.01, durationMs: 200)
                gate.beginFinish()
                var tick = 0
                while true {
                    let speaking = tick < 2
                    let samples = (0..<size).map { Float(($0 + tick) % 151) / (speaking ? 200 : 150_000) }
                    let reason = gate.observe(level: AudioMeter.normalize(samples: samples), durationMs: Double(size) / 16)
                    for chunk in regular.feed(samples: samples) { expected.append(chunk) }
                    if let packet = realtime.feedTail(samples: samples, finishing: reason != nil) { actual.append(packet) }
                    XCTAssertGreaterThanOrEqual(actual.count, expected.count)
                    if reason != nil { break }
                    tick += 1
                }
                if let residual = regular.drain() { expected.append(residual) }
                XCTAssertEqual(actual, expected)
                XCTAssertNil(realtime.drain())
                let late: [Float] = [-1, 0.5, 1]
                XCTAssertEqual(realtime.feedTail(samples: late, finishing: true), Data([1, 128, 255, 63, 255, 127]))
                XCTAssertNil(realtime.drain())
            }
        }
    }

    /// Sanity: a feed smaller than the chunk size produces no output yet.
    func testSmallFeedBuffersUntilChunkSizeReached() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 1920)
        let chunks = chunker.feed(samples: Array(repeating: Float(0.5), count: 100))
        XCTAssertTrue(chunks.isEmpty)
    }

    /// Exactly one chunk worth of samples produces exactly one PCM16
    /// chunk of the configured byte size.
    func testFeedingChunkSizeProducesOneChunkOfCorrectByteSize() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 1920)
        let chunks = chunker.feed(samples: Array(repeating: Float(0.5), count: 1920))
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].count, 1920 * 2)
    }

    /// More samples than fit in one chunk produce multiple full chunks
    /// while the remainder stays buffered for the next feed.
    func testMultipleChunksProducedWhenSampleSurplus() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 1920)
        let chunks = chunker.feed(samples: Array(repeating: Float(0.5), count: 1920 * 2 + 100))
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].count, 1920 * 2)
        XCTAssertEqual(chunks[1].count, 1920 * 2)
    }

    /// PCM16 conversion: 0.0 → 0, 1.0 → Int16.max, -1.0 → -Int16.max.
    /// Verifies that the chunk bytes parse back to the expected Int16 values.
    func testFloatToInt16Conversion() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 4)
        let mid = Array(repeating: Float(0.0), count: 1)
        let one = Array(repeating: Float(1.0), count: 1)
        let negOne = Array(repeating: Float(-1.0), count: 1)
        let half = Array(repeating: Float(0.5), count: 1)
        let chunks = chunker.feed(samples: mid + one + negOne + half)
        XCTAssertEqual(chunks.count, 1)
        let bytes = chunks[0]
        // Little-endian Int16 decode
        func i16(_ off: Int) -> Int16 {
            return Int16(bytes[off]) | (Int16(bytes[off + 1]) << 8)
        }
        XCTAssertEqual(i16(0), 0)
        XCTAssertEqual(i16(2), Int16.max)
        XCTAssertEqual(i16(4), -Int16.max)
        XCTAssertEqual(i16(6), Int16(0.5 * Float(Int16.max)))
    }

    /// Out-of-range floats (e.g. clipping from a boosted input) are
    /// clamped to ±1.0 before conversion to keep Int16 saturated.
    func testFloatClampsBeyondRange() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 2)
        let chunks = chunker.feed(samples: [Float(2.0), Float(-2.0)])
        XCTAssertEqual(chunks.count, 1)
        let bytes = chunks[0]
        func i16(_ off: Int) -> Int16 {
            return Int16(bytes[off]) | (Int16(bytes[off + 1]) << 8)
        }
        XCTAssertEqual(i16(0), Int16.max)
        XCTAssertEqual(i16(2), -Int16.max)
    }

    /// `drain()` flushes any partial buffered samples as a final (possibly
    /// short) chunk — used at end-of-stream so no audio is lost.
    func testDrainEmitsResidualSamples() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 1920)
        _ = chunker.feed(samples: Array(repeating: Float(0.5), count: 100))
        let residual = chunker.drain()
        XCTAssertEqual(residual?.count, 200) // 100 samples * 2 bytes
    }

    func testDrainAfterChunkBoundaryReturnsNilWhenEmpty() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 1920)
        _ = chunker.feed(samples: Array(repeating: Float(0.5), count: 1920))
        XCTAssertNil(chunker.drain())
    }

    func testUnevenFeedsKeepByteOrderAcrossSeveralChunksAndTheTail() {
        var chunker = StreamingAudioChunker(chunkSampleCount: 2)
        XCTAssertTrue(chunker.feed(samples: [0]).isEmpty)
        let chunks = chunker.feed(samples: [1, -1, 0.5, -0.5, 2, -2])
        XCTAssertEqual(chunks, [Data([0, 0, 255, 127]), Data([1, 128, 255, 63]), Data([1, 192, 255, 127])])
        XCTAssertEqual(chunker.drain(), Data([1, 128]))
        XCTAssertNil(chunker.drain())
    }
}
