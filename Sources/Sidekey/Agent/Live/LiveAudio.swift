import AppKit
import AVFoundation
import WhytapAudioTap

enum LiveFailure: Error, Equatable {
    case microphone, route, recognition, audio, agent, focus, busy, interrupted, actionsOff, accessibility, unfinished, missed
    var message: String {
        switch self {
        case .microphone: return "Allow Microphone in Settings"
        case .route: return "Set up Agent voice in Keys & models"
        case .recognition: return "Couldn’t transcribe. Check Agent voice"
        case .missed: return "Didn’t catch that. Say it again"
        case .unfinished: return "Say the whole request, then release"
        case .audio: return "Check the microphone"
        case .actionsOff: return "Turn on actions in Agent settings"
        case .accessibility: return "Allow Whytap in Accessibility, then retry"
        case .agent: return "Connect Whytap Agent first"
        case .focus: return "Select an app and try again"
        case .busy: return "Finish the current recording first"
        case .interrupted: return "Audio changed. Start Live again"
        }
    }
}

@MainActor
protocol LiveMicrophone: AnyObject {
    func start() throws -> AsyncThrowingStream<Data, Error>
    func stop()
}

/// A continuous tap is installed only for an explicitly opened Live session.
/// The recognition service does not own the microphone. Each utterance gets
/// its own existing Whytap transcription session.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
final class LiveMicrophoneInput: LiveMicrophone {
    private let engine = AVAudioEngine()
    private var tap = false
    private var output: AsyncThrowingStream<Data, Error>.Continuation?
    private var observer: NSObjectProtocol?

    func start() throws -> AsyncThrowingStream<Data, Error> {
        guard !tap, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw LiveFailure.microphone }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else { throw LiveFailure.audio }
        let (stream, sink) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingNewest(100))
        output = sink
        let consumer = LiveAudioConversion(converter: converter, target: target, sink: sink)
        guard WhytapInstallInputTap(input, format, consumer.receive) else {
            stop()
            throw LiveFailure.interrupted
        }
        tap = true
        do {
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw LiveFailure.audio
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: .main) { _ in sink.finish(throwing: LiveFailure.interrupted) }
        return stream
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        if tap { engine.inputNode.removeTap(onBus: 0); tap = false }
        engine.stop()
        output?.finish()
        output = nil
    }
}

/// AVAudioEngine invokes the tap on its audio queue. No actor hop can
/// outlive the input buffer and no file or shared turn archive is created.
final class LiveAudioConversion: @unchecked Sendable {
    let converter: AVAudioConverter
    let target: AVAudioFormat
    let sink: AsyncThrowingStream<Data, Error>.Continuation
    init(converter: AVAudioConverter, target: AVAudioFormat, sink: AsyncThrowingStream<Data, Error>.Continuation) {
        self.converter = converter
        self.target = target
        self.sink = sink
    }

    func receive(_ input: AVAudioPCMBuffer, time: AVAudioTime) {
        guard input.frameLength > 0 else { return }
        let capacity = ceil(Double(input.frameLength) * target.sampleRate / converter.inputFormat.sampleRate) + 32
        guard capacity.isFinite, capacity >= 1, capacity <= 96_000,
              let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity)) else {
            sink.finish(throwing: LiveFailure.audio)
            return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, flag in
            if supplied { flag.pointee = .noDataNow; return nil }
            supplied = true
            flag.pointee = .haveData
            return input
        }
        guard status != .error, error == nil, let bytes = converted.int16ChannelData else {
            sink.finish(throwing: LiveFailure.audio)
            return
        }
        guard converted.frameLength > 0 else { return }
        if case .dropped = sink.yield(Data(bytes: bytes[0], count: Int(converted.frameLength) * 2)) {
            // A broken sentence must never become a different command.
            sink.finish(throwing: LiveFailure.interrupted)
        }
    }
}
