import CoreAudio
import Foundation
import os

/// Who reads Whytap Microphone right now, watched off the main thread: the
/// HAL stalls for seconds while devices come up, exactly when a call starts.
/// `anyReading`: some process records from it (a call app, or Whytap's own
/// Drop when Whytap Microphone is the system input). `callReading`: a
/// process other than Whytap does.
// WHY: docs/decisions/2026-07-08-meeting-audio-hal-scan-off-main.md
// WHY: .project-docs/decisions/2026-12-04-voice-always-on-microphone.md
final class WhytapMicrophoneMonitor: @unchecked Sendable {
    struct State: Equatable {
        var installed = false
        var anyReading = false
        var callReading = false
    }

    /// Called on the main actor when the state changes.
    var onChange: (@MainActor (State) -> Void)?

    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "voice-relay")
    private let queue = DispatchQueue(label: "com.rootwise.sidekey.voice.monitor", qos: .utility)
    /// Only touched on `queue`.
    private var state = State()
    private var microphoneID: AudioObjectID?
    private var listeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var runningListener: (AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)?
    private var poll: DispatchSourceTimer?
    private var started = false

    func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            listen(on: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDevices) { [weak self] in
                self?.refresh()
            }
            refresh()
        }
    }

    func stop() {
        queue.async { [self] in
            started = false
            for (object, address, block) in listeners {
                var address = address
                AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            }
            listeners = []
            watchRunning(nil)
            poll?.cancel()
            poll = nil
        }
    }

    /// On `queue`.
    private func refresh() {
        guard started else { return }
        let microphone = VoiceAudioDevices.deviceID(uid: WhytapMicrophoneIdentity.microphoneUID)
        let feed = VoiceAudioDevices.deviceID(uid: WhytapMicrophoneIdentity.feedUID)
        if microphone != microphoneID { watchRunning(microphone) }
        let anyReading = microphone.map(Self.isRunningSomewhere) ?? false
        let next = State(installed: microphone != nil && feed != nil,
                         anyReading: anyReading,
                         callReading: anyReading && microphone.map(Self.anotherProcessIsReading) ?? false)
        // A call can join while Whytap's own Drop already reads the device:
        // the running flag does not change then, so look again now and then.
        if next.anyReading && !next.callReading { startPolling() } else { stopPolling() }
        guard next != state else { return }
        state = next
        os_log("whytap microphone readers any=%d call=%d", log: Self.log, type: .info,
               next.anyReading ? 1 : 0, next.callReading ? 1 : 0)
        let onChange = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { onChange?(next) } }
    }

    private func watchRunning(_ microphone: AudioObjectID?) {
        if let (object, address, block) = runningListener {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
            runningListener = nil
        }
        microphoneID = microphone
        guard let microphone else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        if AudioObjectAddPropertyListenerBlock(microphone, &address, queue, block) == noErr {
            runningListener = (microphone, address, block)
        }
    }

    private func listen(on object: AudioObjectID, selector: AudioObjectPropertySelector,
                        _ action: @escaping () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr {
            listeners.append((object, address, block))
        }
    }

    private func startPolling() {
        guard poll == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        poll = timer
    }

    private func stopPolling() {
        poll?.cancel()
        poll = nil
    }

    static func isRunningSomewhere(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// A process other than this one records input from `device`.
    static func anotherProcessIsReading(_ device: AudioObjectID) -> Bool {
        let me = getpid()
        return processObjects().contains { process in
            guard pid(of: process) != me, isRunningInput(process) else { return false }
            return inputDevices(of: process).contains(device)
        }
    }

    private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func pid(of process: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : -1
    }

    private static func isRunningInput(_ process: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func inputDevices(of process: AudioObjectID) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(process, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices
    }
}
