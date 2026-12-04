import CoreAudio
import Foundation
import os

/// Whytap Microphone without translation: the physical microphone passes
/// through at full level, so a call app can keep Whytap Microphone selected
/// for good. The same audio path as a Voice session (VoiceAudioIO), with
/// nothing sent anywhere: no provider, no network.
// WHY: .project-docs/decisions/2026-12-04-voice-always-on-microphone.md
@MainActor
final class VoiceRelay {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "voice-relay")
    /// Device lookups and IO block on the HAL: never on the main thread.
    private let queue = DispatchQueue(label: "com.rootwise.sidekey.voice.relay", qos: .userInitiated)
    private let devices: @Sendable () -> (input: AudioDeviceID?, output: AudioDeviceID?)
    private let makeAudio: @Sendable () -> VoiceAudioIOing
    private let debounce: Duration
    private let retryDelay: Duration
    /// Failed starts in a row before the relay waits for the next change
    /// (a call joining or leaving, a device coming back).
    static let retryLimit = 5
    /// Device-change rebuilds allowed a minute; more are ignored, so a
    /// flapping device cannot chop the user's voice all call long.
    static let rebuildLimit = 5
    private var failures = 0
    private var rebuilds: [ContinuousClock.Instant] = []
    private var io: VoiceAudioIOing?
    private var wanted = false
    /// Bumped on every start and stop, so a late start never outlives a stop.
    private var generation = 0
    private var restartTask: Task<Void, Never>?

    private(set) var isRunning = false

    init(devices: @escaping @Sendable () -> (input: AudioDeviceID?, output: AudioDeviceID?) = {
             (VoiceAudioDevices.inputDevice(), VoiceAudioDevices.outputDevice())
         },
         makeAudio: @escaping @Sendable () -> VoiceAudioIOing = { VoiceAudioIO() },
         debounce: Duration = .milliseconds(400),
         retryDelay: Duration = .seconds(1)) {
        self.devices = devices
        self.makeAudio = makeAudio
        self.debounce = debounce
        self.retryDelay = retryDelay
    }

    /// Idempotent.
    func set(running: Bool) {
        guard running != wanted else { return }
        wanted = running
        failures = 0
        if running { start() } else { stop() }
    }

    private func start() {
        generation += 1
        let current = generation
        let devices = devices
        let audio = makeAudio()
        audio.onConfigurationChange = { [weak self] in
            Task { @MainActor in self?.deviceChanged() }
        }
        queue.async {
            let found = devices()
            var started = false
            if let input = found.input, let output = found.output {
                do {
                    let mix = try audio.start(input: input, output: output, providerRate: 16_000,
                                              onProviderAudio: nil)
                    mix.setOriginalLevel(decibels: 0)
                    started = true
                } catch {
                    os_log("voice relay could not start", log: Self.log, type: .error)
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard current == self.generation else {
                        if started { self.queue.async { audio.stop() } }
                        return
                    }
                    guard started else {
                        self.startFailed()
                        return
                    }
                    self.failures = 0
                    self.io = audio
                    self.isRunning = true
                    os_log("voice relay on", log: Self.log, type: .info)
                }
            }
        }
    }

    private func stop() {
        generation += 1
        restartTask?.cancel()
        restartTask = nil
        let old = io
        io = nil
        if isRunning { os_log("voice relay off", log: Self.log, type: .info) }
        isRunning = false
        queue.async { old?.stop() }
    }

    /// No microphone yet, or the HAL was still moving devices: try again
    /// shortly, a few times, so the call does not stay silent. After that
    /// the next `set(running: true)` starts over.
    private func startFailed() {
        failures += 1
        guard failures < Self.retryLimit else {
            os_log("voice relay gave up after %d tries", log: Self.log, type: .error, failures)
            wanted = false
            return
        }
        restartTask?.cancel()
        let delay = retryDelay
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.wanted, !self.isRunning else { return }
            self.start()
        }
    }

    /// A headset came or went, or the call switched the rate: rebuild once
    /// the burst settles.
    private func deviceChanged() {
        guard wanted else { return }
        let now = ContinuousClock.now
        rebuilds = rebuilds.filter { now - $0 < .seconds(60) }
        guard rebuilds.count < Self.rebuildLimit else {
            os_log("voice relay ignored a device change", log: Self.log, type: .info)
            return
        }
        rebuilds.append(now)
        restartTask?.cancel()
        let debounce = debounce
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard let self, !Task.isCancelled, self.wanted else { return }
            self.stop()
            self.start()
        }
    }
}
