import CoreAudio
import XCTest
@testable import Sidekey

/// Device lookup, versions and the "in use" watch, all through a fake HAL.
/// WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
@MainActor
final class WhytapMicrophoneDeviceTests: XCTestCase {
    private let bundled = URL(fileURLWithPath: "/Applications/Whytap.app/Contents/Resources/WhytapMicrophone.driver")
    private let installed = WhytapMicrophoneIdentity.installedDriverURL

    private func makeDevice(_ hal: FakeWhytapMicrophoneHAL, installedVersion: String?,
                            bundledVersion: String? = "1") -> WhytapMicrophoneDevice {
        let bundled = bundled
        let installed = installed
        return WhytapMicrophoneDevice(hal: hal, bundledDriverURL: bundled, installedDriverURL: installed) { url in
            switch url {
            case bundled: return bundledVersion
            case installed: return installedVersion
            default: return nil
            }
        }
    }

    // MARK: Versions

    func test_versionComparisonIsNumeric() {
        XCTAssertEqual(WhytapMicrophoneVersion.compare("1", "2"), .orderedAscending)
        XCTAssertEqual(WhytapMicrophoneVersion.compare("10", "9"), .orderedDescending)
        XCTAssertEqual(WhytapMicrophoneVersion.compare("2", "2"), .orderedSame)
        XCTAssertEqual(WhytapMicrophoneVersion.compare("1.2", "1.10"), .orderedAscending)
        XCTAssertEqual(WhytapMicrophoneVersion.compare("2", "2.0"), .orderedSame)
        XCTAssertEqual(WhytapMicrophoneVersion.compare(" 3\n", "3"), .orderedSame)
        XCTAssertEqual(WhytapMicrophoneVersion.compare("beta", "0"), .orderedSame)
    }

    func test_versionIsReadFromTheBundlesInfoPlist() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhytapMicrophoneDeviceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("WhytapMicrophone.driver", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"),
                                                withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": WhytapMicrophoneIdentity.driverBundleIdentifier,
                                   "CFBundleVersion": "7"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))

        XCTAssertEqual(WhytapMicrophoneVersion.read(bundleAt: bundle), "7")
        XCTAssertNil(WhytapMicrophoneVersion.read(bundleAt: root.appendingPathComponent("Missing.driver")))
    }

    func test_installationStateComparesDiskWithLoadedDevices() {
        typealias Status = WhytapMicrophoneStatus
        XCTAssertEqual(Status.installation(microphonePresent: false, feedPresent: false,
                                           installedVersion: nil, bundledVersion: "1"), .notInstalled)
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: true,
                                           installedVersion: "1", bundledVersion: "1"), .installed)
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: true,
                                           installedVersion: "1", bundledVersion: "2"),
                       .outdated(installed: "1", bundled: "2"))
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: true,
                                           installedVersion: "3", bundledVersion: "2"), .installed,
                       "a newer plug-in than the app's is kept, never downgraded")
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: true,
                                           installedVersion: "1", bundledVersion: nil), .installed,
                       "a build without a bundled driver still reports what is installed")
        XCTAssertEqual(Status.installation(microphonePresent: false, feedPresent: false,
                                           installedVersion: "2", bundledVersion: "2"), .restartNeeded,
                       "copied but not loaded by coreaudiod yet")
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: false,
                                           installedVersion: "2", bundledVersion: "2"), .restartNeeded)
        XCTAssertEqual(Status.installation(microphonePresent: true, feedPresent: true,
                                           installedVersion: nil, bundledVersion: "2"), .restartNeeded,
                       "removed from disk while coreaudiod still serves it")
    }

    // MARK: Lookup

    func test_refreshFindsBothDevicesByUID() {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 71, feed: 72)
        let device = makeDevice(hal, installedVersion: "1")

        let status = device.refresh()

        XCTAssertEqual(status.installation, .installed)
        XCTAssertEqual(status.microphoneID, 71)
        XCTAssertEqual(status.feedID, 72)
        XCTAssertEqual(status.installedVersion, "1")
        XCTAssertEqual(status.bundledVersion, "1")
        XCTAssertFalse(status.isMicrophoneInUse)
        XCTAssertEqual(Set(hal.lookups), [WhytapMicrophoneIdentity.microphoneUID, WhytapMicrophoneIdentity.feedUID])
        XCTAssertEqual(hal.runningQueries, [71], "only the Microphone is asked whether a call app records")

        hal.running = [71]
        XCTAssertTrue(device.refresh().isMicrophoneInUse)
    }

    func test_refreshWithoutThePlugIn() {
        let hal = FakeWhytapMicrophoneHAL()
        let device = makeDevice(hal, installedVersion: nil)

        let status = device.refresh()

        XCTAssertEqual(status.installation, .notInstalled)
        XCTAssertNil(status.microphoneID)
        XCTAssertNil(status.feedID)
        XCTAssertFalse(status.isMicrophoneInUse)
        XCTAssertTrue(hal.runningQueries.isEmpty)
        XCTAssertTrue(hal.listeners.isEmpty, "refresh alone registers no listener")
    }

    func test_outdatedInstallIsReported() {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 71, feed: 72)
        let device = makeDevice(hal, installedVersion: "1", bundledVersion: "2")
        XCTAssertEqual(device.refresh().installation, .outdated(installed: "1", bundled: "2"))
    }

    func test_onChangeFiresOnlyWhenTheStatusChanges() {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 71, feed: 72)
        let device = makeDevice(hal, installedVersion: "1")
        var changes: [WhytapMicrophoneStatus] = []
        device.onChange = { changes.append($0) }

        device.refresh()
        device.refresh()
        XCTAssertEqual(changes.count, 1)

        hal.running = [71]
        device.refresh()
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes.last?.isMicrophoneInUse, true)
    }

    // MARK: Observation

    func test_observationFollowsCallAppsAndDeviceListChanges() throws {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 71, feed: 72)
        let device = makeDevice(hal, installedVersion: "1")
        var changes: [WhytapMicrophoneStatus] = []
        device.onChange = { changes.append($0) }
        let system = AudioObjectID(kAudioObjectSystemObject)

        device.startObserving()
        XCTAssertTrue(device.isObserving)
        XCTAssertEqual(hal.activeListeners.count, 2)
        XCTAssertTrue(hal.activeListeners.contains { $0.selector == kAudioHardwarePropertyDevices && $0.objectID == system })
        XCTAssertTrue(hal.activeListeners.contains {
            $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere && $0.objectID == 71
        })
        XCTAssertEqual(changes.last?.installation, .installed)

        // A call app starts recording from Whytap Microphone.
        hal.running = [71]
        hal.fire(kAudioDevicePropertyDeviceIsRunningSomewhere, of: 71)
        XCTAssertEqual(changes.last?.isMicrophoneInUse, true)

        // coreaudiod restarted: the devices come back with new IDs.
        hal.running = []
        hal.installBothDevices(microphone: 81, feed: 82)
        hal.fire(kAudioHardwarePropertyDevices, of: system)
        XCTAssertEqual(device.status.microphoneID, 81)
        XCTAssertEqual(device.status.isMicrophoneInUse, false)
        let running = hal.activeListeners.filter { $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere }
        XCTAssertEqual(running.map(\.objectID), [81], "the listener moves to the new Microphone")

        // coreaudiod dropped the devices while the files are still installed.
        hal.devices = [:]
        hal.fire(kAudioHardwarePropertyDevices, of: system)
        XCTAssertNil(device.status.microphoneID)
        XCTAssertEqual(device.status.installation, .restartNeeded)
        XCTAssertFalse(hal.activeListeners.contains { $0.selector == kAudioDevicePropertyDeviceIsRunningSomewhere },
                       "no listener is left on a device that is gone")

        device.stopObserving()
        XCTAssertFalse(device.isObserving)
        XCTAssertTrue(hal.activeListeners.isEmpty)
    }

    // MARK: Contract with the driver sources

    func test_swiftIdentityMatchesTheDriverSources() throws {
        let root = try projectRoot()
        let source = try String(contentsOf: root.appendingPathComponent("Drivers/WhytapMicrophone/WhytapMicrophone.c"),
                                encoding: .utf8)
        XCTAssertTrue(source.contains(#"CFSTR("\#(WhytapMicrophoneIdentity.microphoneUID)")"#))
        XCTAssertTrue(source.contains(#"CFSTR("\#(WhytapMicrophoneIdentity.feedUID)")"#))
        XCTAssertTrue(source.contains(#"CFSTR("Whytap Microphone")"#))
        XCTAssertTrue(source.contains(#"CFSTR("Whytap Microphone Feed")"#))
        XCTAssertTrue(source.contains("WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md"))

        let data = try Data(contentsOf: root.appendingPathComponent("Drivers/WhytapMicrophone/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, WhytapMicrophoneIdentity.driverBundleIdentifier)
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "WhytapMicrophone")
        let version = try XCTUnwrap(info["CFBundleVersion"] as? String)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Int(version)), 1, "CFBundleVersion is an integer from 1")
        let types = try XCTUnwrap(info["CFPlugInTypes"] as? [String: [String]])
        let factories = try XCTUnwrap(types["443ABAB8-E7B3-491A-B985-BEB9187030DB"],
                                      "registered for the AudioServerPlugIn type")
        let factoryNames = try XCTUnwrap(info["CFPlugInFactories"] as? [String: String])
        XCTAssertEqual(factories.compactMap { factoryNames[$0] }, ["WhytapMicrophone_Create"])
    }

    /// The driver is bundled at Contents/Resources/WhytapMicrophone.driver by
    /// both packaging scripts, and the release build signs it (hardened
    /// runtime) before the app so the outer signature seals a signed driver.
    func test_packagingBundlesAndSignsTheDriverBeforeTheApp() throws {
        let root = try projectRoot()
        let dmg = try String(contentsOf: root.appendingPathComponent("scripts/build-dmg.sh"), encoding: .utf8)
        let dev = try String(contentsOf: root.appendingPathComponent("scripts/dev-run.sh"), encoding: .utf8)
        let destination = #""${APP_BUNDLE}/Contents/Resources/WhytapMicrophone.driver""#
        for (name, script) in [("build-dmg.sh", dmg), ("dev-run.sh", dev)] {
            XCTAssertTrue(script.contains("scripts/build-hal-driver.sh"), "\(name) builds the driver")
            XCTAssertTrue(script.contains(destination), "\(name) copies it into Contents/Resources")
        }
        let signDriver = try XCTUnwrap(dmg.range(of: "Code signing WhytapMicrophone.driver"))
        let signApp = try XCTUnwrap(dmg.range(of: #"--entitlements "#, options: .backwards))
        XCTAssertLessThan(signDriver.lowerBound, signApp.lowerBound)
        XCTAssertNotNil(dmg.range(of: "--options runtime", range: signDriver.upperBound..<signApp.lowerBound))
        XCTAssertTrue(dmg.contains(#""Contents/Resources/WhytapMicrophone.driver""#),
                      "release verification covers the driver's signature")
        XCTAssertTrue(FileManager.default.isExecutableFile(
            atPath: root.appendingPathComponent("scripts/build-hal-driver.sh").path))
    }

    private func projectRoot() throws -> URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) { return url }
            url.deleteLastPathComponent()
        }
        throw NSError(domain: "WhytapMicrophoneDeviceTests", code: 1)
    }
}
