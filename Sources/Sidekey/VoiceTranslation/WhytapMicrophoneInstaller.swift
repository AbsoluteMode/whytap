import Foundation

// WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
// A HAL plug-in can only be installed into /Library/Audio/Plug-Ins/HAL by an
// administrator, and coreaudiod loads it only after a restart of coreaudiod
// (or of the Mac). The steps follow the 2025-2026 failures on macOS 15 and 26:
// never overwrite the bundle in place (a stale cached signature mtime gets the
// plug-in killed at load), so remove it and copy a fresh one with ditto, which
// keeps the files' modification times; strip extended attributes (a foreign
// xattr makes the plug-in scan skip the bundle without an error); root:wheel
// and 755; restart coreaudiod with killall (launchctl kickstart is refused
// under SIP). When the devices still do not appear, ask for a restart.

/// The administrator shell commands that install and remove the plug-in.
/// Pure text: tests read it, nothing here runs it.
enum WhytapMicrophoneInstallScript {
    enum Failure: Error, Equatable {
        /// The source is not a bundle named WhytapMicrophone.driver.
        case unexpectedDriver
        /// The source path contains control characters or is not absolute.
        case unsafePath
        /// The source is the installed copy itself; removing it first would
        /// delete what is about to be copied.
        case sourceIsInstalledCopy
    }

    static var destinationPath: String { WhytapMicrophoneIdentity.installedDriverURL.path }

    /// Removes any installed copy, copies `bundledDriver` in its place and
    /// restarts coreaudiod. Every path is single-quoted for /bin/sh.
    static func install(bundledDriver: URL) throws -> String {
        let source = bundledDriver.standardizedFileURL.path
        guard bundledDriver.lastPathComponent == WhytapMicrophoneIdentity.driverBundleName else {
            throw Failure.unexpectedDriver
        }
        guard source.hasPrefix("/"),
              !source.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw Failure.unsafePath
        }
        guard source != destinationPath else { throw Failure.sourceIsInstalledCopy }
        let destination = shellQuoted(destinationPath)
        return [
            "/bin/mkdir -p \(shellQuoted(WhytapMicrophoneIdentity.installDirectory.path))",
            "/bin/rm -rf \(destination)",
            "/usr/bin/ditto \(shellQuoted(source)) \(destination)",
            "/usr/bin/xattr -cr \(destination)",
            "/usr/sbin/chown -R root:wheel \(destination)",
            "/bin/chmod -R 755 \(destination)",
            restartCoreAudio
        ].joined(separator: " && ")
    }

    /// Removes the installed copy and restarts coreaudiod.
    static func uninstall() -> String {
        ["/bin/rm -rf \(shellQuoted(destinationPath))", restartCoreAudio].joined(separator: " && ")
    }

    /// coreaudiod restarts by itself after being stopped; every app's audio
    /// pauses for a moment. A failed killall leaves the decision to the
    /// device check that follows ("restart needed").
    private static let restartCoreAudio = "(/usr/bin/killall coreaudiod || true)"

    /// AppleScript that runs `shellCommand` as root after the system's
    /// administrator password dialog, which shows `prompt`.
    static func appleScript(running shellCommand: String, prompt: String) -> String {
        "do shell script \(appleScriptString(shellCommand)) with prompt \(appleScriptString(prompt)) "
            + "with administrator privileges"
    }

    /// `value` as one /bin/sh word: single quotes, each inner quote as '\''.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// `value` as an AppleScript string literal.
    static func appleScriptString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }
}

// MARK: - Privileged runner

enum WhytapMicrophonePrivilegedResult: Equatable {
    case succeeded
    /// The user closed the password dialog.
    case cancelled
    case failed(String)
}

/// Runs an AppleScript with administrator privileges. Tests use a fake that
/// records the script and runs nothing.
protocol WhytapMicrophonePrivilegedRunner {
    @MainActor func run(appleScript source: String) -> WhytapMicrophonePrivilegedResult
}

/// `NSAppleScript` "do shell script … with administrator privileges".
/// NSAppleScript is used on the main thread only; the call returns after the
/// user answers the system's password dialog and the commands finish.
struct AppleScriptPrivilegedRunner: WhytapMicrophonePrivilegedRunner {
    /// userCanceledErr: the user clicked Cancel in the password dialog.
    private static let userCancelled = -128

    @MainActor func run(appleScript source: String) -> WhytapMicrophonePrivilegedResult {
        guard let script = NSAppleScript(source: source) else {
            return .failed("The install script could not be prepared.")
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return .succeeded }
        let number = (error[NSAppleScript.errorNumber] as? Int) ?? 0
        if number == Self.userCancelled { return .cancelled }
        return .failed((error[NSAppleScript.errorMessage] as? String) ?? "Error \(number)")
    }
}

// MARK: - Installer

/// Installs or removes Whytap Microphone when the user asks. One password
/// dialog per action; afterwards it waits up to `pollTimeout` for coreaudiod
/// to load (or drop) both devices and otherwise reports that a restart of
/// the Mac is needed.
@MainActor
final class WhytapMicrophoneInstaller {
    enum Outcome: Equatable {
        /// Both devices are loaded.
        case installed
        /// Neither device is loaded any more.
        case removed
        /// The files changed but coreaudiod did not follow in time.
        case restartNeeded
        /// The user closed the password dialog; nothing changed.
        case cancelled
        case failed(String)
    }

    private let hal: WhytapMicrophoneHAL
    private let runner: WhytapMicrophonePrivilegedRunner
    private let bundledDriverURL: URL?
    private let driverExists: (URL) -> Bool
    private let pollTimeout: TimeInterval
    private let pollInterval: TimeInterval
    private let sleep: (TimeInterval) async -> Void

    init(hal: WhytapMicrophoneHAL = CoreAudioWhytapMicrophoneHAL(),
         runner: WhytapMicrophonePrivilegedRunner = AppleScriptPrivilegedRunner(),
         bundledDriverURL: URL? = WhytapMicrophoneIdentity.bundledDriverURL(),
         driverExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
         pollTimeout: TimeInterval = 10,
         pollInterval: TimeInterval = 0.25,
         sleep: @escaping (TimeInterval) async -> Void = { seconds in
             try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
         }) {
        self.hal = hal
        self.runner = runner
        self.bundledDriverURL = bundledDriverURL
        self.driverExists = driverExists
        self.pollTimeout = pollTimeout
        self.pollInterval = max(pollInterval, 0.01)
        self.sleep = sleep
    }

    static let installPrompt = "Whytap wants to install Whytap Microphone, a microphone that call apps can choose."
    static let uninstallPrompt = "Whytap wants to remove Whytap Microphone."

    func install() async -> Outcome {
        guard let bundledDriverURL, driverExists(bundledDriverURL) else {
            return .failed("This copy of Whytap does not include Whytap Microphone.")
        }
        let command: String
        do {
            command = try WhytapMicrophoneInstallScript.install(bundledDriver: bundledDriverURL)
        } catch {
            return .failed("Whytap Microphone cannot be installed from this location.")
        }
        let source = WhytapMicrophoneInstallScript.appleScript(running: command, prompt: Self.installPrompt)
        if let outcome = Self.outcome(of: runner.run(appleScript: source)) { return outcome }
        return await waitForDevices(present: true) ? .installed : .restartNeeded
    }

    func uninstall() async -> Outcome {
        let source = WhytapMicrophoneInstallScript.appleScript(
            running: WhytapMicrophoneInstallScript.uninstall(), prompt: Self.uninstallPrompt
        )
        if let outcome = Self.outcome(of: runner.run(appleScript: source)) { return outcome }
        return await waitForDevices(present: false) ? .removed : .restartNeeded
    }

    /// Nil when the commands ran and the devices are to be checked.
    private static func outcome(of result: WhytapMicrophonePrivilegedResult) -> Outcome? {
        switch result {
        case .succeeded: return nil
        case .cancelled: return .cancelled
        case .failed(let message): return .failed(message)
        }
    }

    /// Polls until both devices are present (or both absent). The time is
    /// counted in polls, so a test's instant `sleep` still ends the wait.
    private func waitForDevices(present: Bool) async -> Bool {
        var waited: TimeInterval = 0
        while true {
            let microphone = hal.deviceID(forUID: WhytapMicrophoneIdentity.microphoneUID) != nil
            let feed = hal.deviceID(forUID: WhytapMicrophoneIdentity.feedUID) != nil
            if present ? (microphone && feed) : (!microphone && !feed) { return true }
            if waited >= pollTimeout { return false }
            await sleep(pollInterval)
            waited += pollInterval
        }
    }
}
