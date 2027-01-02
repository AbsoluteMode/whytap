import SwiftUI

/// Only microphone and keyboard gate dictation. Keep optional requests
/// on this page, out of shortcut repair and subsequent Drop setup.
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

    private var opening: Bool { model.route?.goal == nil }
    private var screenReady: Bool { permissions.screenRecordingGranted && !permissions.screenNeedsRestart }

    var body: some View {
        OnboardingTaskPage(title: "Permissions.") {
            VStack(spacing: 0) {
                if !keyboardOnly {
                    row("Microphone", .microphone, detail: microphoneDetail) {
                        control(microphone, title: "Microphone")
                    }
                }
                row("Keyboard control", .keyboard, detail: keyboardDetail) {
                    control(keyboard, title: "Keyboard control")
                }
                if opening {
                    Divider().padding(.vertical, 4)
                    VStack(spacing: 0) {
                        if model.offersSystemAudio {
                            row("System audio", nil, detail: "Meeting Notes and live subtitles.", optional: true) {
                                systemAudioControl
                            }
                        }
                        row("Screen recording", .screenRecording, detail: screenDetail, optional: true) {
                            screenControl
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { if $0 { dwell.latch() } }
                }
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

    private var screenDetail: String {
        if permissions.screenNeedsRestart { return model.restartNote ?? "Restart Whytap to use screen access." }
        if permissions.settingsOnly && !screenReady && model.requested.contains(.screenRecording) {
            return "Click +, add Whytap, then restart it."
        }
        return "Shot and sharing your screen with Agent."
    }

    @ViewBuilder private var screenControl: some View {
        if screenReady {
            allowed
        } else if permissions.screenNeedsRestart {
            restart
        } else if model.screenAsking {
            Text("Waiting…").foregroundStyle(OnboardingTheme.muted)
        } else {
            allow("Screen Recording", action: model.requestScreenRecording)
        }
    }

    @ViewBuilder private var systemAudioControl: some View {
        if model.heardSystemAudio {
            allowed
        } else if model.systemAudioAsked {
            // AudioCapture does not report the answer. Never turn a successful
            // request into another required action or an unverified checkmark.
            Text("Requested").foregroundStyle(OnboardingTheme.muted)
                .help("To change access, open System Settings → Privacy & Security → Screen & System Audio Recording.")
        } else {
            allow("System Audio Recording", action: model.askSystemAudio)
        }
    }

    private func allow(_ permission: String, action: @escaping () -> Void) -> some View {
        Button("Allow", action: action)
            .buttonStyle(OnboardingFeedbackButtonStyle(shape: .capsule))
            .accessibilityLabel("Allow \(permission)")
    }

    private var allowed: some View {
        Label("Allowed", systemImage: "checkmark").foregroundStyle(OnboardingWireframeInk.greenColor)
    }

    private var restart: some View {
        Button(model.restartPending ? "Restarting…" : "Restart") {
            guard !model.restartPending, !model.isPreview else { return }
            model.restartWhytap()
        }
        .buttonStyle(OnboardingFeedbackButtonStyle(shape: .capsule))
        .disabled(model.restartPending || model.isPreview)
    }

    private var microphoneDetail: String {
        switch microphone {
        case .microphonePending: return "Choose Allow in the macOS prompt."
        case .openMicrophoneSettings: return "Turn on Whytap in Microphone to dictate."
        case .restricted: return "This Mac restricts microphone access."
        default: return "Your voice for dictation and calls."
        }
    }

    private var keyboardDetail: String {
        switch keyboard {
        case .next: return keyboardOnly ? "Use your shortcut to ask Whytap." : "Recognizes your shortcut and inserts text."
        case .allowKeyboard: return keyboardOnly ? "Use your shortcut and paste answers." : "Use your shortcut and insert text."
        case .restart: return model.restartNote ?? "Restart Whytap to apply keyboard access."
        case .addWhytap where !model.requested.contains(.keyboard):
            return keyboardOnly ? "Use your shortcut to ask Whytap." : "Use your shortcut and insert text."
        default:
            if keyboardOnly { return keyboard.instruction(for: .call) ?? "" }
            return Self.keyboardHint(for: keyboard)
        }
    }

    // The shared page has space for two lines below the title, even while
    // macOS is handling Allow. The separate Agent page has room for the full guide.
    static func keyboardHint(for action: OnboardingAccessAction) -> String {
        switch action {
        case .addWhytap: return "Click + and add Whytap.\nChoose Override System Protections."
        case .overrideProtection: return "Choose Override System Protections."
        case .accessibility: return "Turn on Whytap in Accessibility."
        case .inputMonitoring: return "Add Whytap in Input Monitoring."
        default: return action.instruction ?? ""
        }
    }

    private func row<Control: View>(_ title: String, _ kind: OnboardingAccessKind?, detail: String,
                                    optional: Bool = false, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            if let kind {
                PermissionFigure(kind: kind, state: model.accessState(kind.step))
            } else {
                Speaker(heard: model.heardSystemAudio)
                    .frame(width: 128, height: 128)
                    .scaleEffect(0.44)
                    .frame(width: 48, height: 50)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(title)
                        .font(OnboardingTheme.sans(15, weight: .semibold))
                        .foregroundStyle(OnboardingTheme.ink)
                    if optional {
                        Text("Optional").font(OnboardingTheme.sans(12)).foregroundStyle(OnboardingTheme.muted)
                    }
                }
                Text(detail)
                    .font(OnboardingTheme.sans(12.5))
                    .foregroundStyle(kind == .keyboard && keyboard == .restart && model.restartNote != nil
                                     ? OnboardingWireframeInk.amberColor : OnboardingTheme.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            control()
                .font(OnboardingTheme.sans(13, weight: .medium))
                .fixedSize()
        }
        .frame(minHeight: opening ? 56 : 90)
    }

    private struct PermissionFigure: View {
        let kind: OnboardingAccessKind
        let state: OnboardingAccessState
        @State private var motion = OnboardingAccessMotion()

        var body: some View {
            OnboardingAccessFigure(kind: kind, state: state, motion: motion)
                .frame(width: 128, height: 128)
                .scaleEffect(0.44)
                .frame(width: 48, height: 50)
        }
    }

    @ViewBuilder private func control(_ action: OnboardingAccessAction, title: String) -> some View {
        switch action {
        case .next:
            allowed
        case .microphonePending:
            Text("Waiting…").foregroundStyle(OnboardingTheme.muted)
        case .restricted:
            Text("Restricted").foregroundStyle(OnboardingWireframeInk.amberColor)
        case .restart:
            restart
        default:
            allow(title) {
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
        }
    }
}

/// The same wire and light as the microphone. The sound waves are decorative.
private struct Speaker: View {
    let heard: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let solid: OnboardingWireSolid = {
        var mesh = OnboardingAccessFigures.Builder(norm: 1, shift: 0)
        let outline = [(-0.88, -0.29), (-0.56, -0.29), (-0.04, -0.74),
                       (-0.04, 0.74), (-0.56, 0.29), (-0.88, 0.29)]
        for z in [-0.25, 0.25] {
            let face = outline.map { mesh.point($0.0, $0.1, z, dot: true) }
            for i in face.indices {
                mesh.edge(face[i], face[(i + 1) % face.count])
                if z > 0 { mesh.edge(face[i], i) }
            }
            mesh.edge(face[1], face[4])
        }
        for radius in [0.32, 0.61, 0.9] {
            let arc = (-5...5).map { i in
                let a = Double(i) * 0.15
                return mesh.point(radius * cos(a), radius * sin(a), 0, dot: abs(i) == 5)
            }
            for i in 1..<arc.count { mesh.edge(arc[i - 1], arc[i]) }
        }
        return mesh.solid
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { tick in
            Canvas { context, size in
                let tilt = reduceMotion ? 0 : sin(tick.date.timeIntervalSinceReferenceDate * 0.54) * 0.11
                let tint = heard ? OnboardingWireframeInk.green : OnboardingWireframeInk.rose
                Self.solid.draw(in: &context, center: CGPoint(x: size.width / 2, y: size.height / 2),
                                worldZ: 0, radius: OnboardingAccessFigure.radius,
                                angles: (ax: -0.2, ay: -0.48 + tilt, az: 0.03),
                                style: .init(specular: .init(rgb: tint, strength: 0.72,
                                                             light: (0.44, -0.52, 0.72), dots: true), keyStage: true))
            }
        }
    }
}
