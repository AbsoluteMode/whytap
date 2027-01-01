import SwiftUI

@MainActor
struct SettingsPermissionsView: View {
    @ObservedObject var viewModel: PermissionsSettingsViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Permissions")
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .foregroundStyle(MacSettingsTheme.text).accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 18)
                    MacCard {
                        permissionRow(
                            icon: "keyboard.fill",
                            title: "Keyboard control",
                            subtitle: viewModel.keyboardNeedsRestart ? viewModel.restartBlocked
                                : viewModel.settingsOnly && !viewModel.keyboardReady
                                ? PermissionsSettingsViewModel.keyboardSettingsGuide : "For shortcuts and typing into other apps.",
                            granted: viewModel.keyboardReady && !viewModel.keyboardNeedsRestart,
                            requested: viewModel.keyboardOpensSettings,
                            needsRestart: viewModel.keyboardNeedsRestart,
                            action: viewModel.requestAccessibility
                        )
                        MacRowSeparator()
                        permissionRow(
                            icon: "mic.fill",
                            title: "Microphone",
                            subtitle: "For dictation, voice questions and meeting notes.",
                            granted: viewModel.snapshot.microphoneGranted,
                            action: viewModel.requestMicrophone
                        )
                        MacRowSeparator()
                        permissionRow(
                            icon: "rectangle.dashed.badge.record",
                            title: "Screen Recording",
                            subtitle: viewModel.screenNeedsRestart && viewModel.restartBlocked != nil ? viewModel.restartBlocked
                                : viewModel.settingsOnly && !viewModel.screenRecordingGranted
                                ? PermissionsSettingsViewModel.screenSettingsGuide
                                : "For screenshots. If macOS asks to reopen Whytap, finish your current work first.",
                            granted: viewModel.screenRecordingGranted && !viewModel.screenNeedsRestart,
                            requested: viewModel.screenRecordingRequested || viewModel.settingsOnly,
                            isRequesting: viewModel.isRequestingScreenRecording,
                            needsRestart: viewModel.screenNeedsRestart,
                            action: { Task { await viewModel.requestScreenRecording() } }
                        )
                    }
                }

                if viewModel.dropHotkeyStatus != .ready {
                    DropShortcutStatusSection(viewModel: viewModel)
                }
                MacButton(title: "Refresh", style: .default) { viewModel.refresh() }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .onAppear { viewModel.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refresh(restartRecoveryPolling: false)
        }
    }

    private func permissionRow(
        icon: String,
        title: String,
        subtitle: String? = nil,
        granted: Bool,
        requested: Bool = false,
        isRequesting: Bool = false,
        needsRestart: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        MacRow(
            title: title,
            subtitle: subtitle,
            leading: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 22)
            },
            trailing: {
                Group {
                    if granted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.green)
                            .accessibilityLabel("\(title): Allowed")
                    } else if needsRestart {
                        // 27.3: the grant made in System Settings works after a restart.
                        // WHY: .project-docs/decisions/2026-11-23-keyboard-control-protection-override.md
                        MacButton(title: "Restart Whytap", style: .default) { viewModel.restartWhytap() }
                            .fixedSize()
                            .accessibilityLabel("Restart Whytap to turn on \(title)")
                    } else if isRequesting {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Waiting for \(title) permission")
                    } else {
                        // After the system request the same button leads to the pane.
                        MacButton(title: requested ? "Open Settings" : "Allow", style: .default, action: action)
                            .fixedSize()
                            .accessibilityLabel(requested ? "Open System Settings for \(title)" : "Allow \(title)")
                    }
                }
                .frame(minWidth: 60, minHeight: 26)
            }
        )
    }
}
