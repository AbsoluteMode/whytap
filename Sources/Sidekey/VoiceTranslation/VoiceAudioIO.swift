import AVFoundation
import CoreAudio
import Foundation
import os

/// Core Audio lookups Voice needs: devices by UID, the default input, and
/// which devices are Whytap's own (never captured as "the microphone").
enum VoiceAudioDevices {
    /// Developer override for the output device (for example BlackHole's
    /// `BlackHole2ch_UID`) while the driver is not installed. Not in the UI.
    static let outputOverrideKey = "sidekey.translation.voiceOutputDeviceUID"

    static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func uid(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
              let value = uid?.takeRetainedValue() else { return nil }
        return value as String
    }

    static func defaultInput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }

    /// Where the user listens (headphones or speakers): Test plays there.
    /// Never Whytap's own feed.
    static func listeningDevice() -> AudioDeviceID? {
        guard let device = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice), !isWhytap(device) else { return nil }
        return device
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// The output Voice writes to: Whytap Microphone's feed when installed,
    /// else the developer override, else none.
    static func outputDevice(defaults: UserDefaults = .standard) -> AudioDeviceID? {
        // The hidden output the driver copies to the visible Whytap Microphone.
        if let feed = deviceID(uid: WhytapMicrophoneIdentity.feedUID) { return feed }
        if let uid = defaults.string(forKey: outputOverrideKey), let device = deviceID(uid: uid) { return device }
        return nil
    }

    /// The physical microphone: the default input, unless that is Whytap's
    /// own device (a user may make Whytap Microphone the default for apps
    /// without a picker). Then the built-in microphone, else any other input.
    /// Never Whytap's own device: the call would hear itself.
    static func inputDevice() -> AudioDeviceID? {
        if let device = defaultInput(), !isWhytap(device) { return device }
        let others = allDevices().filter { hasInput($0) && !isWhytap($0) }
        return others.first { transportType(of: $0) == kAudioDeviceTransportTypeBuiltIn } ?? others.first
    }

    static func isWhytap(_ device: AudioDeviceID) -> Bool {
        uid(of: device)?.hasPrefix(WhytapMicrophoneIdentity.driverBundleIdentifier) ?? false
    }

    static func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices
    }

    static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    static func transportType(of device: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

/// Streaming sample-rate and format conversion that keeps its filter state
/// between buffers, so chunk edges do not click.
final class PCMStreamConverter {
    let inputFormat: AVAudioFormat
    let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else { return nil }
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = converter
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil else { return nil }
        return output
    }

    static func monoInt16(rate: Double) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
    }

    static func monoFloat(rate: Double) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    }

    /// Mono PCM16 little-endian bytes as a buffer.
    static func buffer(int16 data: Data, rate: Double) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: monoInt16(rate: rate), frameCapacity: frames),
              let destination = buffer.int16ChannelData?[0] else { return nil }
        data.withUnsafeBytes { raw in
            for index in 0..<Int(frames) {
                destination[index] = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
            }
        }
        buffer.frameLength = frames
        return buffer
    }

    /// A mono PCM16 buffer as little-endian bytes.
    static func data(int16 buffer: AVAudioPCMBuffer) -> Data {
        guard let source = buffer.int16ChannelData?[0] else { return Data() }
        var data = Data(capacity: Int(buffer.frameLength) * 2)
        for index in 0..<Int(buffer.frameLength) {
            withUnsafeBytes(of: source[index].littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}

enum VoiceAudioError: Error, Equatable {
    case noOutputDevice
    case noInputDevice
    case deviceRefused(OSStatus)
    case badFormat
}

/// The two audio ends of a Voice session: the physical microphone, read
/// straight from its device by a Core Audio IOProc, and the output device
/// the call reads (Whytap Microphone's feed), rendered from `VoiceMixCore`
/// by an AVAudioEngine. Separate clocks; the mix core absorbs the drift.
/// Every call blocks on the HAL: never on the main thread.
// WHY: docs/decisions/2026-07-08-meeting-audio-hal-scan-off-main.md
// WHY: .project-docs/decisions/2026-12-01-voice-translation-gemini-session.md
// (an AVAudioEngine input node bound to a device ID captured nothing and
// reported a configuration change right after every start).
final class VoiceAudioIO: @unchecked Sendable {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "voice-audio")
    private let outEngine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private(set) var mix: VoiceMixCore?
    /// Used only by `playTranslation`, from one task at a time.
    private var translationConverter: PCMStreamConverter?
    private var observers: [NSObjectProtocol] = []
    /// The microphone's IOProc and the device it reads.
    private var micDevice = AudioDeviceID(kAudioObjectUnknown)
    private var micProc: AudioDeviceIOProcID?
    private let micQueue = DispatchQueue(label: "com.rootwise.sidekey.voice.microphone", qos: .userInteractive)
    private let deviceQueue = DispatchQueue(label: "com.rootwise.sidekey.voice.devices")
    private var listeners: [DeviceListener] = []
    /// The output engine stopped because its device changed (a call app may
    /// switch Whytap Microphone to 44.1 kHz), or the microphone went away,
    /// changed its rate or format, or a new physical default input appeared.
    /// Called on any thread; the owner rebuilds the IO.
    var onConfigurationChange: (@Sendable () -> Void)?

    private struct DeviceListener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    /// Starts output first (so the call never reads a stopped device), then
    /// the microphone. `onProviderAudio` gets mono PCM16 at `providerRate`;
    /// without it (the relay) nothing is converted for a provider and the
    /// mix holds no translation.
    func start(input: AudioDeviceID, output: AudioDeviceID, providerRate: Double,
               onProviderAudio: (@Sendable (Data) -> Void)?) throws -> VoiceMixCore {
        try Self.setDevice(output, on: outEngine.outputNode)
        let outputRate = outEngine.outputNode.outputFormat(forBus: 0).sampleRate
        guard outputRate > 0 else { throw VoiceAudioError.badFormat }
        let mix = VoiceMixCore(sampleRate: outputRate,
                               translationSeconds: onProviderAudio == nil ? 0 : VoiceMixCore.translationLimitSeconds)
        let monoOut = PCMStreamConverter.monoFloat(rate: outputRate)
        let node = AVAudioSourceNode(format: monoOut) { _, _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            if let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) {
                mix.render(into: data, frames: Int(frameCount))
            }
            return noErr
        }
        outEngine.attach(node)
        outEngine.connect(node, to: outEngine.mainMixerNode, format: monoOut)
        try outEngine.start()
        sourceNode = node
        self.mix = mix

        do {
            let micFormat = try Self.inputFormat(of: input)
            guard let toMix = PCMStreamConverter(from: micFormat, to: monoOut) else { throw VoiceAudioError.badFormat }
            let toProvider = try onProviderAudio.map { sink -> (PCMStreamConverter, @Sendable (Data) -> Void) in
                guard let converter = PCMStreamConverter(from: micFormat,
                                                         to: PCMStreamConverter.monoInt16(rate: providerRate))
                else { throw VoiceAudioError.badFormat }
                return (converter, sink)
            }
            // The converters keep state between chunks; only micQueue uses them.
            var proc: AudioDeviceIOProcID?
            try Self.check(AudioDeviceCreateIOProcIDWithBlock(&proc, input, micQueue) { _, inputData, _, _, _ in
                guard let buffer = Self.firstStream(of: inputData, format: micFormat) else { return }
                if let mixed = toMix.convert(buffer), let channel = mixed.floatChannelData?[0] {
                    mix.pushOriginal(UnsafeBufferPointer(start: channel, count: Int(mixed.frameLength)))
                }
                if let (converter, sink) = toProvider, let converted = converter.convert(buffer) {
                    let data = PCMStreamConverter.data(int16: converted)
                    if !data.isEmpty { sink(data) }
                }
            })
            micDevice = input
            micProc = proc
            try Self.check(AudioDeviceStart(input, proc))
            listenForMicrophoneChanges(input)
        } catch {
            stop()
            throw error
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: outEngine, queue: nil
        ) { [weak self] _ in
            os_log("voice audio output configuration changed", log: Self.log, type: .info)
            self?.onConfigurationChange?()
        })
        os_log("voice audio started out_rate=%.0f", log: Self.log, type: .info, outputRate)
        return mix
    }

    /// Translated speech already waiting beyond this plays faster.
    static let speedUpBacklogSeconds = 0.3
    /// Gemini sends speech at about the pace it is spoken (queue at most
    /// 0.2-0.5 s on 2026-12-03), so playing faster than that only drains
    /// the backlog; any faster and the speech would break into gaps.
    static let speedUpRate = 1.15

    /// 1 while the translation keeps up, `speedUpRate` while a backlog waits.
    static func playbackRate(pendingSeconds: Double) -> Double {
        pendingSeconds > speedUpBacklogSeconds ? speedUpRate : 1
    }

    /// Queues translated speech (mono PCM16) for the call. Call from one
    /// task at a time: the converter keeps state between chunks.
    func playTranslation(_ pcm: Data, sampleRate: Int) {
        guard let mix else { return }
        if translationConverter?.inputFormat.sampleRate != Double(sampleRate) {
            translationConverter = PCMStreamConverter(from: PCMStreamConverter.monoInt16(rate: Double(sampleRate)),
                                                      to: PCMStreamConverter.monoFloat(rate: mix.sampleRate))
        }
        guard let input = PCMStreamConverter.buffer(int16: pcm, rate: Double(sampleRate)),
              let output = translationConverter?.convert(input),
              let channel = output.floatChannelData?[0] else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
        let rate = Self.playbackRate(pendingSeconds: mix.pendingTranslationSeconds)
        if rate > 1 {
            SpeechTimeCompressor.compress(Array(samples), rate: rate, sampleRate: mix.sampleRate)
                .withUnsafeBufferPointer { mix.pushTranslation($0) }
        } else {
            mix.pushTranslation(samples)
        }
    }

    func stopMicrophone() {
        removeListeners()
        guard let proc = micProc else { return }
        AudioDeviceStop(micDevice, proc)
        AudioDeviceDestroyIOProcID(micDevice, proc)
        micProc = nil
        micDevice = AudioDeviceID(kAudioObjectUnknown)
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        stopMicrophone()
        if outEngine.isRunning { outEngine.stop() }
        if let sourceNode { outEngine.detach(sourceNode) }
        sourceNode = nil
        outEngine.reset()
    }

    /// The microphone's first input stream as Core Audio hands it to an
    /// IOProc: interleaved linear PCM, usually Float32.
    static func inputFormat(of device: AudioDeviceID) throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &description) == noErr else {
            throw VoiceAudioError.noInputDevice
        }
        return try format(of: description)
    }

    static func format(of description: AudioStreamBasicDescription) throws -> AVAudioFormat {
        var description = description
        guard description.mFormatID == kAudioFormatLinearPCM,
              description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 || description.mChannelsPerFrame == 1,
              description.mSampleRate > 0, description.mChannelsPerFrame > 0, description.mBytesPerFrame > 0,
              let format = AVAudioFormat(streamDescription: &description)
        else { throw VoiceAudioError.badFormat }
        return format
    }

    /// The first stream of an IOProc's input (a device may have several) as
    /// a buffer the converters take.
    static func firstStream(of list: UnsafePointer<AudioBufferList>, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard bytesPerFrame > 0, let first = buffers.first, let source = first.mData else { return nil }
        let frames = Int(first.mDataByteSize) / bytesPerFrame
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let destination = buffer.mutableAudioBufferList.pointee.mBuffers.mData else { return nil }
        memcpy(destination, source, frames * bytesPerFrame)
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    /// The microphone disappears, changes rate or format, or the default
    /// input moves to another physical device: the owner rebuilds onto it.
    private func listenForMicrophoneChanges(_ input: AudioDeviceID) {
        let changed: @Sendable () -> Void = { [weak self] in
            os_log("voice microphone changed", log: Self.log, type: .info)
            self?.onConfigurationChange?()
        }
        for (selector, scope) in [(kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput)] {
            addListener(on: input, selector: selector, scope: scope, changed)
        }
        addListener(on: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDefaultInputDevice,
                    scope: kAudioObjectPropertyScopeGlobal) {
            // Whytap Microphone made the default keeps the same physical input.
            if VoiceAudioDevices.inputDevice() != input { changed() }
        }
    }

    private func addListener(on object: AudioObjectID, selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope, _ action: @escaping @Sendable () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        if AudioObjectAddPropertyListenerBlock(object, &address, deviceQueue, block) == noErr {
            listeners.append(DeviceListener(object: object, address: address, block: block))
        }
    }

    private func removeListeners() {
        for var listener in listeners {
            AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, deviceQueue, listener.block)
        }
        listeners = []
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw VoiceAudioError.deviceRefused(status) }
    }

    private static func setDevice(_ device: AudioDeviceID, on node: AVAudioIONode) throws {
        guard let unit = node.audioUnit else { throw VoiceAudioError.badFormat }
        var device = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        try check(status)
    }
}
