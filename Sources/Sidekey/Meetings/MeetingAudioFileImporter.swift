import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Why a dropped file did not become a meeting. Nothing was staged or sent.
enum MeetingAudioImportError: Error, Equatable {
    /// Neither an audio nor a video file (a document, a folder).
    case notAudio
    /// A file that could not be opened or decoded (damaged, or a format or
    /// codec AVFoundation does not read).
    case unreadable
    /// A video without a sound track, or a file that decodes to no samples.
    case noAudio
    /// Longer than one meeting upload can carry.
    case tooLong
    /// Meeting Notes cannot take it now: switched off, or no store or staging folder.
    case unavailable
}

/// What the user asked for by the box the file was put in.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
enum MeetingFileImportMode: String, Sendable, CaseIterable {
    /// "Transcribe": the meeting is stored with its transcript only. Nothing
    /// goes to the Meeting notes model; Make notes can write the notes later.
    case transcript
    /// "Note": the transcript and the notes, like a recorded meeting.
    case notes
}

/// Turns an audio file, or the sound of a video file, into what `MeetingRecorder` leaves behind: 16 kHz mono
/// PCM16 WAV chunks in a staging directory. From there a dropped file is an
/// ordinary finished recording for the meeting pipeline (manifest, speech
/// provider, kept transcript, notes, retries, retention).
///
/// The file is decoded on this Mac by AVFoundation and read only; the audio
/// leaves the Mac later, to the Meetings provider, exactly like a recording.
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
struct MeetingAudioFileImporter: Sendable {
    struct Converted: Equatable, Sendable {
        let chunkURLs: [URL]
        let durationSeconds: TimeInterval
    }

    /// The recorder's chunk length (`MeetingsConfig.chunkRotationSeconds`).
    static let chunkByteCount = 30 * MeetingAudioUpload.bytesPerSecond
    /// What `MeetingAudioUpload` can put behind one WAV header (about 37 hours).
    static let maxPCMBytes = Int(UInt32.max) - 36

    /// A recording by its type: an audio file, or a video (meetings are often
    /// saved as .mp4 or .mov by Zoom, Teams, Meet or a screen recorder). Only a
    /// video's sound is ever read; its picture is never decoded or copied.
    static func isRecordingFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    /// The file's name without its extension: the meeting's label until its
    /// notes give it a title.
    static func title(of url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(120))
    }

    /// The file's sound tracks, or why it cannot be taken: a container
    /// AVFoundation does not open (webm, ogg), a video without sound, a file
    /// longer than one upload carries. Reads the file's header only.
    private static func soundTracks(of asset: AVURLAsset) async throws -> [AVAssetTrack] {
        let tracks: [AVAssetTrack]
        let duration: CMTime
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
            duration = try await asset.load(.duration)
        } catch {
            throw MeetingAudioImportError.unreadable
        }
        // A video without a sound track (a silent screen recording).
        guard !tracks.isEmpty else { throw MeetingAudioImportError.noAudio }
        if duration.isNumeric,
           duration.seconds * Double(MeetingAudioUpload.bytesPerSecond) > Double(Self.maxPCMBytes) {
            throw MeetingAudioImportError.tooLong
        }
        return tracks
    }

    /// Why `url` will not become a meeting, without decoding it, or `nil`.
    /// A file that passes can still fail while it is decoded (damaged data).
    static func refusal(for url: URL) async -> MeetingAudioImportError? {
        guard isRecordingFile(url) else { return .notAudio }
        do {
            _ = try await soundTracks(of: AVURLAsset(url: url))
            return nil
        } catch {
            return (error as? MeetingAudioImportError) ?? .unreadable
        }
    }

    /// Decodes `source` into `dir` (created here). Throws a
    /// `MeetingAudioImportError`; the caller removes `dir` after a failure.
    func convert(_ source: URL, into dir: URL) async throws -> Converted {
        let asset = AVURLAsset(url: source)
        let tracks = try await Self.soundTracks(of: asset)
        return try Self.decode(asset: asset, tracks: tracks, into: dir)
    }

    private static func decode(asset: AVURLAsset, tracks: [AVAssetTrack], into dir: URL) throws -> Converted {
        guard let reader = try? AVAssetReader(asset: asset) else { throw MeetingAudioImportError.unreadable }
        // Every audio track mixed down and resampled to the pipeline's format.
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MeetingAudioImportError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw MeetingAudioImportError.unreadable }
        defer { reader.cancelReading() }

        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw MeetingAudioImportError.unavailable
        }
        var writer = ChunkWriter(dir: dir)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var data = Data(count: length)
            let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
                guard let base = buffer.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
            }
            guard status == kCMBlockBufferNoErr else { throw MeetingAudioImportError.unreadable }
            try writer.append(data)
            guard writer.totalBytes <= maxPCMBytes else { throw MeetingAudioImportError.tooLong }
        }
        guard reader.status == .completed else { throw MeetingAudioImportError.unreadable }
        try writer.finish()
        guard writer.totalBytes > 0, !writer.chunkURLs.isEmpty else { throw MeetingAudioImportError.noAudio }
        return Converted(
            chunkURLs: writer.chunkURLs,
            durationSeconds: Double(writer.totalBytes) / Double(MeetingAudioUpload.bytesPerSecond)
        )
    }

    /// Writes `chunk-NNN.wav` files with the header `MeetingAudioUpload`
    /// accepts; at most one chunk of audio is held in memory.
    private struct ChunkWriter {
        let dir: URL
        private(set) var chunkURLs: [URL] = []
        private(set) var totalBytes = 0
        private var pending = Data()

        init(dir: URL) { self.dir = dir }

        mutating func append(_ pcm: Data) throws {
            pending.append(pcm)
            while pending.count >= MeetingAudioFileImporter.chunkByteCount {
                try write(pending.prefix(MeetingAudioFileImporter.chunkByteCount))
                pending = Data(pending.dropFirst(MeetingAudioFileImporter.chunkByteCount))
            }
        }

        mutating func finish() throws {
            // PCM16: a trailing odd byte is not a sample.
            let even = pending.count - pending.count % 2
            if even > 0 { try write(pending.prefix(even)) }
            pending = Data()
        }

        private mutating func write(_ body: Data) throws {
            var wav = Data("RIFF".utf8)
            func append(_ value: UInt32) {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
            }
            append(UInt32(body.count) + 36)
            wav.append(Data("WAVEfmt ".utf8)); append(16)
            wav.append(contentsOf: [1, 0, 1, 0]); append(16_000); append(32_000)
            wav.append(contentsOf: [2, 0, 16, 0]); wav.append(Data("data".utf8)); append(UInt32(body.count))
            wav.append(body)
            let url = dir.appendingPathComponent(String(format: "chunk-%03d.wav", chunkURLs.count))
            do {
                try wav.write(to: url, options: [.atomic])
            } catch {
                throw MeetingAudioImportError.unavailable
            }
            chunkURLs.append(url)
            totalBytes += body.count
        }
    }
}
