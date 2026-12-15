import CoreAudio
import Foundation

// WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
// Whytap Microphone is a Core Audio HAL plug-in (Drivers/WhytapMicrophone/)
// with two devices on one clock: the visible input "Whytap Microphone" that
// call apps record from, and the hidden output "Whytap Microphone Feed" that
// Whytap plays its mix into. The plug-in copies the Feed to the Microphone;
// passthrough of the real microphone is the app's job, never the driver's.

/// Fixed identifiers of the Whytap Microphone plug-in. They must match
/// `Drivers/WhytapMicrophone/WhytapMicrophone.c` and its `Info.plist`.
enum WhytapMicrophoneIdentity {
    static let microphoneUID = "com.rootwise.sidekey.microphone.input"
    static let feedUID = "com.rootwise.sidekey.microphone.feed"
    static let driverBundleIdentifier = "com.rootwise.sidekey.microphone"
    static let driverBundleName = "WhytapMicrophone.driver"
    /// Where coreaudiod loads third-party HAL plug-ins from.
    static let installDirectory = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL", isDirectory: true)

    static var installedDriverURL: URL {
        installDirectory.appendingPathComponent(driverBundleName, isDirectory: true)
    }

    /// The copy the app carries in `Contents/Resources` (dev-run.sh, build-dmg.sh).
    static func bundledDriverURL(in bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent(driverBundleName, isDirectory: true)
    }
}

// MARK: - HAL seam

/// Cancels a HAL property observation; cancelling twice is harmless.
final class WhytapMicrophoneObservation {
    private var cancelAction: (() -> Void)?

    init(cancel: @escaping () -> Void) {
        cancelAction = cancel
    }

    func cancel() {
        cancelAction?()
        cancelAction = nil
    }

    deinit {
        cancel()
    }
}

/// The few HAL calls Whytap Microphone needs. `CoreAudioWhytapMicrophoneHAL`
/// talks to the real HAL; tests use a fake so they never touch real devices.
protocol WhytapMicrophoneHAL: AnyObject {
    /// The device with this UID, hidden devices included; nil when absent.
    func deviceID(forUID uid: String) -> AudioObjectID?
    /// `kAudioDevicePropertyDeviceIsRunningSomewhere`: some process does IO
    /// on the device (for the Microphone: a call app is recording from it).
    func isRunningSomewhere(_ deviceID: AudioObjectID) -> Bool
    /// Calls `handler` on the main queue whenever the property changes, until
    /// the observation is cancelled. Nil when the HAL refuses the listener.
    func observe(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID,
                 handler: @escaping @MainActor () -> Void) -> WhytapMicrophoneObservation?
}

/// The client HAL API (CoreAudio.framework), read-only. It never opens IO.
final class CoreAudioWhytapMicrophoneHAL: WhytapMicrophoneHAL {
    func deviceID(forUID uid: String) -> AudioObjectID? {
        VoiceAudioDevices.deviceID(uid: uid)
    }

    func isRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        WhytapMicrophoneMonitor.isRunningSomewhere(deviceID)
    }

    func observe(_ selector: AudioObjectPropertySelector, of objectID: AudioObjectID,
                 handler: @escaping @MainActor () -> Void) -> WhytapMicrophoneObservation? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // The HAL calls the block on the queue given here: the main queue.
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        guard AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, block) == noErr else {
            return nil
        }
        return WhytapMicrophoneObservation {
            var removal = address
            AudioObjectRemovePropertyListenerBlock(objectID, &removal, DispatchQueue.main, block)
        }
    }
}

// MARK: - Versions

/// The plug-in's CFBundleVersion: an integer that grows with every driver
/// change, so the app can tell a stale install from a current one.
enum WhytapMicrophoneVersion {
    /// Compares CFBundleVersion strings numerically, component by component:
    /// "9" < "10", "1.2" < "1.10", "2" == "2.0". A missing or non-numeric
    /// component counts as 0.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = components(lhs)
        let right = components(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    /// CFBundleVersion of the bundle at `url`, read from
    /// `Contents/Info.plist`; nil when the bundle or the key is missing.
    static func read(bundleAt url: URL) -> String? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let info = object as? [String: Any] else { return nil }
        if let version = info["CFBundleVersion"] as? String {
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = info["CFBundleVersion"] as? NSNumber { return number.stringValue }
        return nil
    }

    private static func components(_ version: String) -> [UInt64] {
        version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { UInt64($0) ?? 0 }
    }
}

// MARK: - Status

/// What the app knows about Whytap Microphone on this Mac.
struct WhytapMicrophoneStatus: Equatable {
    enum Installation: Equatable {
        /// No plug-in on disk and no device.
        case notInstalled
        /// Both devices are loaded and the installed plug-in is not older
        /// than the app's copy.
        case installed
        /// The installed plug-in is older than the app's copy: offer to update.
        case outdated(installed: String, bundled: String)
        /// Disk and loaded devices disagree: copied but not loaded yet, or
        /// removed while coreaudiod still serves it. Restarting the Mac fixes it.
        case restartNeeded
    }

    var installation: Installation
    var microphoneID: AudioObjectID?
    var feedID: AudioObjectID?
    var installedVersion: String?
    var bundledVersion: String?
    /// Some process (a call app) is recording from Whytap Microphone.
    var isMicrophoneInUse: Bool

    static let unknown = WhytapMicrophoneStatus(
        installation: .notInstalled, microphoneID: nil, feedID: nil,
        installedVersion: nil, bundledVersion: nil, isMicrophoneInUse: false
    )

    static func installation(microphonePresent: Bool, feedPresent: Bool,
                             installedVersion: String?, bundledVersion: String?) -> Installation {
        guard let installedVersion else {
            return (microphonePresent || feedPresent) ? .restartNeeded : .notInstalled
        }
        if let bundledVersion,
           WhytapMicrophoneVersion.compare(installedVersion, bundledVersion) == .orderedAscending {
            return .outdated(installed: installedVersion, bundled: bundledVersion)
        }
        return (microphonePresent && feedPresent) ? .installed : .restartNeeded
    }
}

// MARK: - Device

/// Finds both Whytap Microphone devices by UID, compares the installed
/// plug-in's version with the app's copy and watches whether a call app is
/// recording from the Microphone. Read-only: it never opens IO and never
/// installs anything (see `WhytapMicrophoneInstaller`).
@MainActor
final class WhytapMicrophoneDevice {
    private let hal: WhytapMicrophoneHAL
    private let bundledDriverURL: URL?
    private let installedDriverURL: URL
    private let readVersion: (URL) -> String?

    private(set) var status = WhytapMicrophoneStatus.unknown
    /// Called on the main actor after a refresh that changed `status`.
    var onChange: ((WhytapMicrophoneStatus) -> Void)?

    private var deviceListObservation: WhytapMicrophoneObservation?
    private var runningObservation: WhytapMicrophoneObservation?
    private var observedMicrophoneID: AudioObjectID?

    init(hal: WhytapMicrophoneHAL = CoreAudioWhytapMicrophoneHAL(),
         bundledDriverURL: URL? = WhytapMicrophoneIdentity.bundledDriverURL(),
         installedDriverURL: URL = WhytapMicrophoneIdentity.installedDriverURL,
         readVersion: @escaping (URL) -> String? = WhytapMicrophoneVersion.read(bundleAt:)) {
        self.hal = hal
        self.bundledDriverURL = bundledDriverURL
        self.installedDriverURL = installedDriverURL
        self.readVersion = readVersion
    }

    var isObserving: Bool { deviceListObservation != nil }

    /// Reads the devices and versions now.
    @discardableResult
    func refresh() -> WhytapMicrophoneStatus {
        let microphoneID = hal.deviceID(forUID: WhytapMicrophoneIdentity.microphoneUID)
        let feedID = hal.deviceID(forUID: WhytapMicrophoneIdentity.feedUID)
        let installedVersion = readVersion(installedDriverURL)
        let bundledVersion = bundledDriverURL.flatMap(readVersion)
        let next = WhytapMicrophoneStatus(
            installation: WhytapMicrophoneStatus.installation(
                microphonePresent: microphoneID != nil, feedPresent: feedID != nil,
                installedVersion: installedVersion, bundledVersion: bundledVersion
            ),
            microphoneID: microphoneID,
            feedID: feedID,
            installedVersion: installedVersion,
            bundledVersion: bundledVersion,
            isMicrophoneInUse: microphoneID.map { hal.isRunningSomewhere($0) } ?? false
        )
        if isObserving { watchMicrophone(microphoneID) }
        if next != status {
            status = next
            onChange?(next)
        }
        return next
    }

    /// Follows the device list (the plug-in loading or going away, which
    /// also changes device IDs) and, while the Microphone exists, whether a
    /// call app records from it.
    func startObserving() {
        guard deviceListObservation == nil else { return }
        deviceListObservation = hal.observe(kAudioHardwarePropertyDevices,
                                            of: AudioObjectID(kAudioObjectSystemObject)) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    func stopObserving() {
        deviceListObservation?.cancel()
        deviceListObservation = nil
        runningObservation?.cancel()
        runningObservation = nil
        observedMicrophoneID = nil
    }

    private func watchMicrophone(_ microphoneID: AudioObjectID?) {
        guard microphoneID != observedMicrophoneID || (microphoneID != nil && runningObservation == nil) else {
            return
        }
        runningObservation?.cancel()
        runningObservation = nil
        observedMicrophoneID = microphoneID
        guard let microphoneID else { return }
        runningObservation = hal.observe(kAudioDevicePropertyDeviceIsRunningSomewhere,
                                         of: microphoneID) { [weak self] in
            self?.refresh()
        }
    }
}
