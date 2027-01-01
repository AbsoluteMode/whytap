import SwiftUI

/// The same actionable shortcut state appears in normal Settings and repair.
/// A failed Carbon registration is not labelled as a missing OS permission.
@MainActor
struct DropShortcutStatusSection: View {
    @ObservedObject var viewModel: PermissionsSettingsViewModel

    private var needsRestart: Bool {
        viewModel.dropHotkeyStatus == .accessibilityRequired && viewModel.keyboardNeedsRestart
    }

    private var message: String {
        if needsRestart { return "Keyboard control takes effect after you restart Whytap." }
        if viewModel.settingsOnly && viewModel.dropHotkeyStatus == .inputMonitoringRequired {
            return "Add Whytap under Input Monitoring in System Settings, then restart Whytap."
        }
        if viewModel.settingsOnly && viewModel.dropHotkeyStatus == .accessibilityRequired {
            return "Follow the Keyboard control steps above to let Drop type in other apps."
        }
        return viewModel.dropHotkeyStatus.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MacGroupTitle(title: "Drop shortcut")
            MacCard {
                MacRow(
                    title: needsRestart ? "Restart required" : viewModel.dropHotkeyStatus.title,
                    subtitle: message,
                    leading: {
                        Image(systemName: viewModel.dropHotkeyStatus == .ready ? "checkmark.circle.fill" : "keyboard")
                            .foregroundStyle(viewModel.dropHotkeyStatus == .ready ? Color.green : Color.orange)
                            .frame(width: 22)
                    },
                    trailing: { EmptyView() }
                )
            }
            if viewModel.dropHotkeyStatus != .ready, !needsRestart {
                HStack(spacing: 10) {
                    MacButton(title: "Retry shortcut", style: .default, action: viewModel.retryDropShortcut)
                    if viewModel.dropHotkeyStatus == .inputMonitoringRequired {
                        MacButton(title: "Open Settings", style: .default, action: viewModel.requestInputMonitoring)
                    } else if viewModel.dropHotkeyStatus == .accessibilityRequired {
                        MacButton(title: "Show Whytap in Finder", style: .default, action: PermissionsHelper.revealCurrentAppBundle)
                    } else if viewModel.dropHotkeyStatus == .shortcutInUse || viewModel.dropHotkeyStatus == .unavailable {
                        MacButton(title: "Hotkeys…", style: .default, action: viewModel.openHotkeys)
                    }
                }
            }
        }
    }
}
