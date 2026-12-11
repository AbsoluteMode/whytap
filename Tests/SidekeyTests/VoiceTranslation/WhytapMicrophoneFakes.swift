import CoreAudio
import Foundation
@testable import Sidekey

/// In-memory HAL: devices by UID, "running somewhere" flags and listeners the
/// test fires by hand. It never reaches Core Audio.
final class FakeWhytapMicrophoneHAL: WhytapMicrophoneHAL {
    final class Listener {
        let selector: AudioObjectPropertySelector
        let objectID: AudioObjectID
        let handler: @MainActor () -> Void
        var isCancelled = false

        init(selector: AudioObjectPropertySelector, objectID: AudioObjectID,
             handler: @escaping @MainActor () -> Void) {
            self.selector = selector
            self.objectID = objectID
            self.handler = handler
        }
    }

    var devices: [String: AudioObjectID] = [:]
    var running: Set<AudioObjectID> = []
    private(set) var lookups: [String] = []
    private(set) var runningQueries: [AudioObjectID] = []
    private(set) var listeners: [Listener] = []

    var activeListeners: [Listener] { listeners.filter { !$0.isCancelled } }

    func installBothDevices(microphone: AudioObjectID, feed: AudioObjectID) {
        devices = [WhytapMicrophoneIdentity.microphoneUID: microphone, WhytapMicrophoneIdentity.feedUID: feed]
    }

    func deviceID(forUID uid: String) -> AudioObjectID? {
        lookups.append(uid)
        return devices[uid]
    }

    func isRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        runningQueries.append(deviceID)
        return running.contains(deviceID)
    }

    func observe(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID,
                 handler: @escaping @MainActor () -> Void) -> WhytapMicrophoneObservation? {
        let listener = Listener(selector: selector, objectID: objectID, handler: handler)
        listeners.append(listener)
        return WhytapMicrophoneObservation { listener.isCancelled = true }
    }

    @MainActor
    func fire(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID) {
        for listener in activeListeners where listener.selector == selector && listener.objectID == objectID {
            listener.handler()
        }
    }
}

/// Records the AppleScript it is given and runs nothing.
@MainActor
final class FakePrivilegedRunner: WhytapMicrophonePrivilegedRunner {
    var result: WhytapMicrophonePrivilegedResult = .succeeded
    var onRun: (() -> Void)?
    private(set) var scripts: [String] = []

    func run(appleScript source: String) -> WhytapMicrophonePrivilegedResult {
        scripts.append(source)
        onRun?()
        return result
    }
}
