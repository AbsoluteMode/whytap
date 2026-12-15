import CoreAudio
import XCTest
@testable import Sidekey

/// The administrator script is tested as text and the installer runs only
/// against a fake runner and a fake HAL: no test asks for a password,
/// touches /Library or restarts coreaudiod.
/// WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
@MainActor
final class WhytapMicrophoneInstallerTests: XCTestCase {
    private let destination = "/Library/Audio/Plug-Ins/HAL/WhytapMicrophone.driver"
    private let bundled = URL(fileURLWithPath: "/Applications/Whytap Beta.app/Contents/Resources/WhytapMicrophone.driver")

    // MARK: Script text

    func test_installScriptIsExactlyTheOrderedQuotedSteps() throws {
        let script = try WhytapMicrophoneInstallScript.install(bundledDriver: bundled)
        let target = "'\(destination)'"
        XCTAssertEqual(script, [
            "/bin/mkdir -p '/Library/Audio/Plug-Ins/HAL'",
            "/bin/rm -rf \(target)",
            "/usr/bin/ditto '/Applications/Whytap Beta.app/Contents/Resources/WhytapMicrophone.driver' \(target)",
            "/usr/bin/xattr -cr \(target)",
            "/usr/sbin/chown -R root:wheel \(target)",
            "/bin/chmod -R 755 \(target)",
            "(/usr/bin/killall coreaudiod || true)"
        ].joined(separator: " && "))

        let order = ["/bin/rm -rf", "/usr/bin/ditto", "/usr/bin/xattr -cr", "/usr/sbin/chown -R root:wheel",
                     "/bin/chmod -R 755", "/usr/bin/killall coreaudiod"]
        let positions = try order.map { try XCTUnwrap(script.range(of: $0), $0).lowerBound }
        XCTAssertEqual(positions, positions.sorted(), "remove, copy, strip xattrs, own, mode, restart coreaudiod")
    }

    func test_installScriptKeepsHostilePathsInsideOneQuotedWord() throws {
        let hostile = URL(fileURLWithPath: "/Users/o'brien/$(touch pwned)/`id`; rm -rf ~/WhytapMicrophone.driver")
        let script = try WhytapMicrophoneInstallScript.install(bundledDriver: hostile)

        XCTAssertTrue(script.contains(#"'/Users/o'\''brien/$(touch pwned)/`id`; rm -rf ~/WhytapMicrophone.driver'"#))
        let unquoted = Self.unquotedShellText(script)
        for forbidden in ["$", "`", ";", ">", "<", "~", "\n"] {
            XCTAssertFalse(unquoted.contains(forbidden), "\(forbidden) outside quotes in: \(unquoted)")
        }
        XCTAssertEqual(unquoted, "/bin/mkdir -p  && /bin/rm -rf  && /usr/bin/ditto '  && /usr/bin/xattr -cr  && "
                       + "/usr/sbin/chown -R root:wheel  && /bin/chmod -R 755  && (/usr/bin/killall coreaudiod || true)")
    }

    func test_scriptsRunOnlyTheExpectedTools() throws {
        let allowed: Set = ["/bin/mkdir", "/bin/rm", "/usr/bin/ditto", "/usr/bin/xattr", "/usr/sbin/chown",
                            "/bin/chmod", "/usr/bin/killall"]
        for script in [try WhytapMicrophoneInstallScript.install(bundledDriver: bundled),
                       WhytapMicrophoneInstallScript.uninstall()] {
            for command in script.components(separatedBy: " && ") {
                let tool = command.trimmingCharacters(in: CharacterSet(charactersIn: "("))
                    .split(separator: " ").first.map(String.init) ?? ""
                XCTAssertTrue(allowed.contains(tool), "unexpected command: \(command)")
            }
            for word in ["sudo", "launchctl", "kickstart", "-9", "curl", "http", "security ", "Keychain", "$HOME"] {
                XCTAssertFalse(script.contains(word), "\(word) in: \(script)")
            }
        }
    }

    func test_uninstallScriptRemovesAndRestartsCoreAudio() {
        XCTAssertEqual(WhytapMicrophoneInstallScript.uninstall(),
                       "/bin/rm -rf '\(destination)' && (/usr/bin/killall coreaudiod || true)")
    }

    func test_installScriptRefusesUnexpectedSources() {
        XCTAssertThrowsError(try WhytapMicrophoneInstallScript.install(
            bundledDriver: URL(fileURLWithPath: "/Applications/Whytap.app/Contents/Resources/Other.driver"))) {
            XCTAssertEqual($0 as? WhytapMicrophoneInstallScript.Failure, .unexpectedDriver)
        }
        XCTAssertThrowsError(try WhytapMicrophoneInstallScript.install(
            bundledDriver: URL(fileURLWithPath: "/tmp/a\nb/WhytapMicrophone.driver"))) {
            XCTAssertEqual($0 as? WhytapMicrophoneInstallScript.Failure, .unsafePath)
        }
        XCTAssertThrowsError(try WhytapMicrophoneInstallScript.install(
            bundledDriver: try XCTUnwrap(URL(string: "relative/WhytapMicrophone.driver")))) {
            XCTAssertEqual($0 as? WhytapMicrophoneInstallScript.Failure, .unsafePath)
        }
        XCTAssertThrowsError(try WhytapMicrophoneInstallScript.install(
            bundledDriver: WhytapMicrophoneIdentity.installedDriverURL)) {
            XCTAssertEqual($0 as? WhytapMicrophoneInstallScript.Failure, .sourceIsInstalledCopy)
        }
    }

    func test_appleScriptEscapesTheCommandAndAsksForAdministrator() {
        let source = WhytapMicrophoneInstallScript.appleScript(running: #"echo "a" \ 'b'"#, prompt: #"Say "hi""#)
        XCTAssertEqual(source, #"do shell script "echo \"a\" \\ 'b'" with prompt "Say \"hi\"" with administrator privileges"#)
    }

    // MARK: Installer flow (fake runner, fake HAL)

    private func makeInstaller(hal: FakeWhytapMicrophoneHAL, runner: FakePrivilegedRunner,
                               bundledDriverURL: URL?, driverExists: Bool = true,
                               onSleep: @escaping () -> Void = {}) -> (WhytapMicrophoneInstaller, () -> Int) {
        var sleeps = 0
        let installer = WhytapMicrophoneInstaller(
            hal: hal, runner: runner, bundledDriverURL: bundledDriverURL,
            driverExists: { _ in driverExists }, pollTimeout: 10, pollInterval: 0.25,
            sleep: { _ in
                sleeps += 1
                onSleep()
            })
        return (installer, { sleeps })
    }

    func test_installRunsOneAdministratorScriptThenWaitsForBothDevices() async throws {
        let hal = FakeWhytapMicrophoneHAL()
        let runner = FakePrivilegedRunner()
        var polls = 0
        let (installer, sleeps) = makeInstaller(hal: hal, runner: runner, bundledDriverURL: bundled) {
            polls += 1
            if polls == 2 { hal.installBothDevices(microphone: 91, feed: 92) }
        }

        let outcome = await installer.install()

        XCTAssertEqual(outcome, .installed)
        XCTAssertEqual(sleeps(), 2)
        let expected = WhytapMicrophoneInstallScript.appleScript(
            running: try WhytapMicrophoneInstallScript.install(bundledDriver: bundled),
            prompt: WhytapMicrophoneInstaller.installPrompt)
        XCTAssertEqual(runner.scripts, [expected])
        XCTAssertTrue(expected.hasSuffix("with administrator privileges"))
    }

    func test_installReportsRestartNeededWhenTheDevicesNeverAppear() async {
        let hal = FakeWhytapMicrophoneHAL()
        let runner = FakePrivilegedRunner()
        let (installer, sleeps) = makeInstaller(hal: hal, runner: runner, bundledDriverURL: bundled)

        let outcome = await installer.install()

        XCTAssertEqual(outcome, .restartNeeded)
        XCTAssertEqual(sleeps(), 40, "10 s in 0.25 s polls")
    }

    func test_installWithOnlyOneDeviceIsNotInstalled() async {
        let hal = FakeWhytapMicrophoneHAL()
        hal.devices = [WhytapMicrophoneIdentity.microphoneUID: 91]
        let (installer, _) = makeInstaller(hal: hal, runner: FakePrivilegedRunner(), bundledDriverURL: bundled)
        let outcome = await installer.install()
        XCTAssertEqual(outcome, .restartNeeded)
    }

    func test_cancelledPasswordDialogStopsBeforeAnyCheck() async {
        let hal = FakeWhytapMicrophoneHAL()
        let runner = FakePrivilegedRunner()
        runner.result = .cancelled
        let (installer, sleeps) = makeInstaller(hal: hal, runner: runner, bundledDriverURL: bundled)

        let outcome = await installer.install()

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(runner.scripts.count, 1)
        XCTAssertTrue(hal.lookups.isEmpty)
        XCTAssertEqual(sleeps(), 0)
    }

    func test_failedScriptIsReported() async {
        let runner = FakePrivilegedRunner()
        runner.result = .failed("ditto: No space left on device")
        let (installer, _) = makeInstaller(hal: FakeWhytapMicrophoneHAL(), runner: runner, bundledDriverURL: bundled)
        let outcome = await installer.install()
        XCTAssertEqual(outcome, .failed("ditto: No space left on device"))
    }

    func test_installWithoutABundledDriverAsksForNothing() async {
        let runner = FakePrivilegedRunner()
        let (missingURL, _) = makeInstaller(hal: FakeWhytapMicrophoneHAL(), runner: runner, bundledDriverURL: nil)
        let (missingFile, _) = makeInstaller(hal: FakeWhytapMicrophoneHAL(), runner: runner,
                                             bundledDriverURL: bundled, driverExists: false)

        let first = await missingURL.install()
        let second = await missingFile.install()

        if case .failed = first {} else { XCTFail("expected a failure, got \(first)") }
        if case .failed = second {} else { XCTFail("expected a failure, got \(second)") }
        XCTAssertTrue(runner.scripts.isEmpty, "no password dialog without a driver to install")
    }

    func test_uninstallWaitsUntilBothDevicesAreGone() async {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 91, feed: 92)
        let runner = FakePrivilegedRunner()
        let (installer, sleeps) = makeInstaller(hal: hal, runner: runner, bundledDriverURL: bundled) {
            hal.devices = [:]
        }

        let outcome = await installer.uninstall()

        XCTAssertEqual(outcome, .removed)
        XCTAssertEqual(sleeps(), 1)
        XCTAssertEqual(runner.scripts, [WhytapMicrophoneInstallScript.appleScript(
            running: WhytapMicrophoneInstallScript.uninstall(), prompt: WhytapMicrophoneInstaller.uninstallPrompt)])
    }

    func test_uninstallReportsRestartNeededWhileCoreAudioKeepsTheDevices() async {
        let hal = FakeWhytapMicrophoneHAL()
        hal.installBothDevices(microphone: 91, feed: 92)
        let (installer, _) = makeInstaller(hal: hal, runner: FakePrivilegedRunner(), bundledDriverURL: bundled)
        let outcome = await installer.uninstall()
        XCTAssertEqual(outcome, .restartNeeded)
    }

    // MARK: Helpers

    /// The parts of a /bin/sh command line outside single quotes, with
    /// backslash-escaped characters kept as written.
    private static func unquotedShellText(_ script: String) -> String {
        var result = ""
        var quoted = false
        var escaped = false
        for character in script {
            if quoted {
                if character == "'" { quoted = false }
                continue
            }
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "'" {
                quoted = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}
