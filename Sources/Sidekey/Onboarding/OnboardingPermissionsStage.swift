import SwiftUI

/// Keep both grants visible while macOS takes the user to a prompt or a settings pane.
struct OnboardingPermissionsStage: View {
    @ObservedObject var model: OnboardingJourneyModel
    @ObservedObject private var permissions: PermissionsSettingsViewModel
    @ObservedObject private var dwell: OnboardingDwellController

    init(model: OnboardingJourneyModel) {
        self.model = model
        permissions = model.permissions
        dwell = model.dwell
    }

    private var keyboardOnly: Bool { model.route?.goal == .call }

    private var microphone: OnboardingAccessAction {
        .microphone(permissions.snapshot.microphoneStatus, state: model.accessState(.microphone))
    }

    private var keyboard: OnboardingAccessAction {
        if !keyboardOnly, !permissions.settingsOnly, permissions.keyboardUsable,
           permissions.dropHotkeyStatus == .inputMonitoringRequired { return .inputMonitoring }
        return .keyboard(settingsOnly: permissions.settingsOnly, setup: permissions.keyboardSetup,
                         state: model.accessState(.keyboard), opensSettings: permissions.keyboardOpensSettings)
    }

    var body: some View {
        OnboardingTaskPage(title: "Permissions.",
                           detail: keyboardOnly ? "Use your shortcut to ask Whytap in any app."
                                                : "Let Whytap type what you say in any app.") {
            VStack(spacing: 0) {
                if !keyboardOnly {
                    row("Microphone", icon: "mic", action: microphone, detail: microphoneDetail)
                    Divider()
                }
                row("Keyboard control", icon: "keyboard", action: keyboard, detail: keyboardDetail)
            }
        } actions: {
            ZStack {
                if !model.allSetupPermissionsGranted {
                    OnboardingTaskSecondary(title: "Set up later", action: model.skip)
                } else if !dwell.isCounting {
                    OnboardingNavigationButton(action: model.next)
                }
            }
            .frame(height: 46)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.recheckPermissions()
        }
    }

    private var microphoneDetail: String {
        switch microphone {
        case .microphonePending: return "Choose Allow in the macOS prompt to dictate."
        case .openMicrophoneSettings: return "Turn on Whytap in Microphone to dictate."
        case .restricted: return "This Mac restricts microphone access."
        default: return "Captures your voice while you dictate."
        }
    }

    private var keyboardDetail: String {
        switch keyboard {
        case .next: return keyboardOnly ? "Use your shortcut to ask Whytap." : "Recognizes your shortcut and inserts text."
        case .allowKeyboard: return keyboardOnly ? "Use your shortcut and paste answers." : "Recognize your shortcut and insert text."
        case .restart: return model.restartNote ?? "Restart Whytap to apply keyboard access."
        default: return keyboard.instruction(for: model.route?.goal) ?? ""
        }
    }

    private func row(_ title: String, icon: String, action: OnboardingAccessAction, detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(OnboardingWireframeInk.roseColor)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(OnboardingTheme.sans(15, weight: .semibold))
                    .foregroundStyle(OnboardingTheme.ink)
                Text(detail)
                    .font(OnboardingTheme.sans(12.5))
                    .foregroundStyle(action == .restart && model.restartNote != nil
                                     ? OnboardingWireframeInk.amberColor : OnboardingTheme.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            control(action, title: title)
                .font(OnboardingTheme.sans(13, weight: .medium))
                .fixedSize()
        }
        .frame(height: 90)
    }

    @ViewBuilder private func control(_ action: OnboardingAccessAction, title: String) -> some View {
        switch action {
        case .next:
            Label("Allowed", systemImage: "checkmark")
                .foregroundStyle(OnboardingWireframeInk.greenColor)
        case .microphonePending:
            Text("Waiting…").foregroundStyle(OnboardingTheme.muted)
        case .restricted:
            Text("Restricted").foregroundStyle(OnboardingWireframeInk.amberColor)
        case .restart:
            Button(model.restartPending ? "Restarting…" : "Restart") {
                if keyboard == .restart, !model.restartPending, !model.isPreview { model.restartWhytap() }
            }
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .capsule))
            .disabled(model.restartPending || model.isPreview)
        default:
            Button(action == .allowKeyboard ? "Allow" : "Open Settings") {
                guard action == microphone || action == keyboard else { return }
                switch action {
                case .openMicrophoneSettings: model.openSystemSettings(for: .microphone)
                case .allowKeyboard, .addWhytap, .overrideProtection: model.requestKeyboard()
                case .accessibility: model.openSystemSettings(for: .keyboard)
                case .inputMonitoring:
                    if permissions.settingsOnly { model.openInputMonitoring() }
                    else { model.requestInputMonitoring() }
                default: break
                }
            }
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .capsule))
            .accessibilityLabel(action == .allowKeyboard ? action.title : "Open Settings for \(title)")
        }
    }
}
