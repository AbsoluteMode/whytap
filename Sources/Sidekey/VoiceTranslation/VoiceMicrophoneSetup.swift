import Foundation

/// Whytap Microphone as Voice's Settings screen shows it: installed or not, in use
/// by a call or not, and the install / update / remove actions.
// WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
@MainActor
final class VoiceMicrophoneSetup: ObservableObject {
    @Published private(set) var status = WhytapMicrophoneStatus.unknown
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    /// The developer override's note (`VoiceFeatureSettings.developerOutput`),
    /// read with the status rather than on every redraw: it asks the HAL.
    @Published private(set) var developerOutput: String?

    private let device: WhytapMicrophoneDevice
    private let installer: WhytapMicrophoneInstaller

    init(device: WhytapMicrophoneDevice? = nil, installer: WhytapMicrophoneInstaller? = nil) {
        self.device = device ?? WhytapMicrophoneDevice()
        self.installer = installer ?? WhytapMicrophoneInstaller()
        self.device.onChange = { [weak self] status in self?.status = status }
    }

    func appear() {
        refresh()
        device.startObserving()
    }

    private func refresh() {
        status = device.refresh()
        developerOutput = VoiceFeatureSettings.developerOutput
    }

    func disappear() {
        device.stopObserving()
    }

    /// Installs, or updates an older copy. The password prompt is macOS's own.
    func install() async {
        guard !busy else { return }
        busy = true
        message = "All sound on this Mac pauses for a moment while Core Audio reloads."
        // Let the message draw before the password dialog holds the app.
        try? await Task.sleep(for: .milliseconds(50))
        let outcome = await installer.install()
        busy = false
        refresh()
        message = Self.text(for: outcome)
    }

    func uninstall() async {
        guard !busy else { return }
        busy = true
        let outcome = await installer.uninstall()
        busy = false
        refresh()
        message = Self.text(for: outcome)
    }

    var statusTitle: String {
        switch status.installation {
        case .notInstalled: return "Not installed"
        case .installed: return status.isMicrophoneInUse ? "In use by a call" : "Installed"
        case .outdated: return "Update available"
        case .restartNeeded: return "Restart needed"
        }
    }

    var summary: String {
        switch status.installation {
        case .notInstalled:
            return "Whytap Microphone is not installed. Calls hear your translation through it."
        case .installed:
            return status.isMicrophoneInUse
                ? "A call is using Whytap Microphone."
                : "Choose “Whytap Microphone” as the microphone in Zoom, Meet or Teams."
        case .outdated:
            return "This Whytap has a newer Whytap Microphone. Update it."
        case .restartNeeded:
            return "Restart the Mac to finish setting up Whytap Microphone."
        }
    }

    var installTitle: String? {
        switch status.installation {
        case .notInstalled: return "Install Whytap Microphone"
        case .outdated: return "Update Whytap Microphone"
        case .installed, .restartNeeded: return nil
        }
    }

    static func text(for outcome: WhytapMicrophoneInstaller.Outcome) -> String? {
        switch outcome {
        case .installed: return "Whytap Microphone is installed."
        case .removed: return "Whytap Microphone was removed."
        case .restartNeeded: return "Restart the Mac to finish: Core Audio did not pick up the change."
        case .cancelled: return nil
        case .failed(let reason): return reason
        }
    }
}
