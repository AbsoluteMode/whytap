import AVFoundation
import CoreAudio
import XCTest
@testable import Sidekey

/// The microphone half of VoiceAudioIO reads the device's first input stream
/// through an IOProc; these cover the format and buffer handling without
/// touching audio hardware.
final class VoiceAudioIOTests: XCTestCase {
    private func float32(rate: Double = 48_000, channels: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
    }

    func test_formatAcceptsInterleavedLinearPCM() throws {
        let mono = try VoiceAudioIO.format(of: float32(channels: 1))
        XCTAssertEqual(mono.sampleRate, 48_000)
        XCTAssertEqual(mono.channelCount, 1)
        let stereo = try VoiceAudioIO.format(of: float32(rate: 44_100, channels: 2))
        XCTAssertEqual(stereo.channelCount, 2)
        XCTAssertTrue(stereo.isInterleaved)
    }

    func test_formatRefusesWhatTheConvertersCannotRead() {
        var compressed = float32(channels: 1)
        compressed.mFormatID = kAudioFormatMPEG4AAC
        XCTAssertThrowsError(try VoiceAudioIO.format(of: compressed))

        var split = float32(channels: 2)
        split.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        split.mBytesPerFrame = 4
        split.mBytesPerPacket = 4
        XCTAssertThrowsError(try VoiceAudioIO.format(of: split))

        XCTAssertThrowsError(try VoiceAudioIO.format(of: float32(rate: 0, channels: 1)))
        XCTAssertThrowsError(try VoiceAudioIO.format(of: float32(channels: 0)))
    }

    /// A device with two input streams hands the IOProc two buffers; only
    /// the first one matches the format Voice read, so only it is used.
    func test_firstStreamCopiesTheFirstBufferOnly() throws {
        let format = try VoiceAudioIO.format(of: float32(channels: 2))
        let expected: [Float] = [0.1, -0.1, 0.2, -0.2, 0.3, -0.3]
        var first = expected
        var second: [Float] = [9, 9, 9, 9]
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        first.withUnsafeMutableBytes { firstBytes in
            second.withUnsafeMutableBytes { secondBytes in
                list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(firstBytes.count),
                                      mData: firstBytes.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(secondBytes.count),
                                      mData: secondBytes.baseAddress)
                guard let buffer = VoiceAudioIO.firstStream(of: list.unsafePointer, format: format) else {
                    return XCTFail("no buffer")
                }
                XCTAssertEqual(buffer.frameLength, 3)
                let samples = buffer.mutableAudioBufferList.pointee.mBuffers.mData!.assumingMemoryBound(to: Float.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: samples, count: 6)), expected)
            }
        }
    }

    func test_firstStreamIgnoresEmptyInput() throws {
        let format = try VoiceAudioIO.format(of: float32(channels: 1))
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
        XCTAssertNil(VoiceAudioIO.firstStream(of: list.unsafePointer, format: format))
        var partial: [UInt8] = [1, 2, 3]
        partial.withUnsafeMutableBytes { bytes in
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 3, mData: bytes.baseAddress)
            XCTAssertNil(VoiceAudioIO.firstStream(of: list.unsafePointer, format: format))
        }
    }
}

/// Playing a translation backlog faster without changing the voice's pitch.
final class SpeechTimeCompressorTests: XCTestCase {
    private func sine(_ hertz: Double, seconds: Double, rate: Double = 48_000) -> [Float] {
        (0..<Int(seconds * rate)).map { Float(0.5 * sin(2 * Double.pi * hertz * Double($0) / rate)) }
    }

    /// Frequency from upward zero crossings, away from the edges.
    private func frequency(_ x: [Float], rate: Double = 48_000) -> Double {
        let body = x[(x.count / 10)..<(x.count * 9 / 10)]
        var crossings = 0
        var previous = body.first ?? 0
        for sample in body.dropFirst() {
            if previous < 0, sample >= 0 { crossings += 1 }
            previous = sample
        }
        return Double(crossings) / (Double(body.count) / rate)
    }

    func test_compressShortensByTheRateAndKeepsThePitch() {
        let input = sine(180, seconds: 1)
        let output = SpeechTimeCompressor.compress(input, rate: 1.15, sampleRate: 48_000)
        XCTAssertEqual(Double(output.count), Double(input.count) / 1.15, accuracy: 48_000 * 0.02)
        XCTAssertEqual(frequency(output), 180, accuracy: 6)
        XCTAssertLessThanOrEqual(output.map(abs).max() ?? 0, 0.52, "overlap-add must not raise the level")
    }

    /// Consecutive chunks join where they did in the input: the output
    /// starts and ends with the input's own samples.
    func test_compressKeepsTheChunkEdges() {
        let input = sine(220, seconds: 0.3)
        let output = SpeechTimeCompressor.compress(input, rate: 1.15, sampleRate: 48_000)
        XCTAssertEqual(Array(output.prefix(100)), Array(input.prefix(100)))
        XCTAssertEqual(Array(output.suffix(100)), Array(input.suffix(100)))
    }

    func test_rateOneAndShortChunksComeBackUnchanged() {
        let input = sine(200, seconds: 0.5)
        XCTAssertEqual(SpeechTimeCompressor.compress(input, rate: 1, sampleRate: 48_000), input)
        let short = sine(200, seconds: 0.05)
        XCTAssertEqual(SpeechTimeCompressor.compress(short, rate: 1.15, sampleRate: 48_000), short)
    }

    func test_onlyABacklogPlaysFaster() {
        XCTAssertEqual(VoiceAudioIO.playbackRate(pendingSeconds: 0), 1)
        XCTAssertEqual(VoiceAudioIO.playbackRate(pendingSeconds: 0.3), 1)
        XCTAssertEqual(VoiceAudioIO.playbackRate(pendingSeconds: 0.31), VoiceAudioIO.speedUpRate)
    }
}
