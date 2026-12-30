import SwiftUI

/// Settings → General (the tab whose raw id is still `other`, so
/// `whytap://settings/other` keeps working).
///
/// Edge appearance, hover, display selection and screenshot protection.
/// Individual tools have their own screens in Features.
// WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
@MainActor
struct SettingsOtherView: View {
    /// Injected (the host owns it as `@StateObject`) so the options list
    /// survives this view's re-inits on tab switches.
    @ObservedObject private var displayPicker: DisplayPickerViewModel
    /// Backing store for the screenshot-protection toggle.
    private let privacyPreferences: PrivacyPreferences
    /// Applies the toggle to the live island panel (host-wired).
    private let screenshotProtectionChanged: (Bool) -> Void
    /// Opens a tab that is no longer in the sidebar (More).
    private let open: (SettingsWindowTab) -> Void
    private let openEdge: () -> Void
    @ObservedObject private var store: HoverLayoutStore

    init(
        displayPicker: DisplayPickerViewModel,
        privacyPreferences: PrivacyPreferences? = nil,
        hoverStore: HoverLayoutStore? = nil,
        openEdge: @escaping () -> Void = {},
        screenshotProtectionChanged: @escaping (Bool) -> Void = { _ in },
        open: @escaping (SettingsWindowTab) -> Void = { _ in }
    ) {
        self.open = open
        self.openEdge = openEdge
        self.store = hoverStore ?? .shared
        self.displayPicker = displayPicker
        let resolvedPrivacy = privacyPreferences ?? .shared
        self.privacyPreferences = resolvedPrivacy
        self.screenshotProtectionChanged = screenshotProtectionChanged
    }

    /// Tabs that left the sidebar and open from General.
    static let moreRows: [(title: String, subtitle: String, tab: SettingsWindowTab)] = [
        ("Backup & sync", "Save a backup or move to another Mac.", .backup),
        ("Connected apps", "Manage GitHub and coding tools.", .integrations),
    ]

    /// Edit and auto-stop both use the current Drop shortcut.
    static func dropVideoShortcuts(_ configuration: HotkeyConfiguration) -> [FeatureVideoShortcut] {
        [FeatureVideoShortcut(label: "Drop", contents: configuration.dropVoiceShortcut.contents)]
    }

    static func googleSearchVideoShortcuts(_ configuration: HotkeyConfiguration) -> [FeatureVideoShortcut] {
        [FeatureVideoShortcut(label: "Text", contents: configuration.googleSearchTextShortcut.contents),
         FeatureVideoShortcut(label: "Voice", contents: configuration.googleSearchVoiceShortcut.contents)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("General")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(MacSettingsTheme.text).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    MacGroupTitle(title: "On this Mac")
                    MacCard {
                        SettingsLink(title: "Edge tools", symbol: "rectangle.rightthird.inset.filled",
                                     detail: "\(HoverToolLayout.countText(store.edgeTools.count)) in Edge") { openEdge() }
                        MacRowSeparator()
                        EdgeDisplayRow(displayPicker: displayPicker)
                        MacRowSeparator()
                        LumiSettingsRow()
                        MacRowSeparator()
                        ScreenshotProtectionRow(privacyPreferences: privacyPreferences,
                                                screenshotProtectionChanged: screenshotProtectionChanged)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    MacGroupTitle(title: "Data & connections")
                    MacCard {
                        ForEach(Array(Self.moreRows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { MacRowSeparator() }
                            SettingsLink(title: row.title, symbol: row.tab == .backup ? "icloud.and.arrow.up" : "link",
                                         detail: row.subtitle) { open(row.tab) }
                        }
                    }
                }
            }
            .frame(maxWidth: SettingsFeaturesView.contentWidth, alignment: .topLeading)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }
}

@MainActor
private struct LumiSettingsRow: View {
    @ObservedObject private var lumi = LumiController.shared

    var body: some View {
        MacRow(title: "Assistant",
               subtitle: "Lumi checks Calendar and Tasks on this Mac. Chat uses your Agent model.") {
            LumiOrb().frame(width: 22, height: 22)
        } trailing: {
            MacSwitch(isOn: Binding(get: { lumi.enabled }, set: { lumi.setEnabled($0) }),
                      size: .compact, label: "Assistant")
        }
    }
}

/// Both pages write the same preference and apply it to the live panel.
struct ScreenshotProtectionRow: View {
    let privacyPreferences: PrivacyPreferences
    let screenshotProtectionChanged: (Bool) -> Void
    @State private var screenshotProtectionEnabled = false

    var body: some View {
        MacRow(title: "Screenshot protection", subtitle: "Hide Whytap in screenshots and screen shares.") {
            Image(systemName: "checkmark.shield").foregroundStyle(MacSettingsTheme.text2)
        } trailing: {
            MacSwitch(isOn: screenshotProtectionToggleBinding, size: .compact, label: "Screenshot protection")
        }
        .onAppear {
            // Re-read live values so a tab revisit (SwiftUI recreates this view)
            // never shows a stale toggle state.
            screenshotProtectionEnabled = privacyPreferences.screenshotProtectionEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: PrivacyPreferences.screenshotProtectionDidSync)) { _ in
            screenshotProtectionEnabled = privacyPreferences.screenshotProtectionEnabled
        }
    }

    /// Binding: persists to `PrivacyPreferences` and lets the host apply the
    /// new value to the live island window.
    private var screenshotProtectionToggleBinding: Binding<Bool> {
        Binding(
            get: { screenshotProtectionEnabled },
            set: { newValue in
                screenshotProtectionEnabled = newValue
                privacyPreferences.screenshotProtectionEnabled = newValue
                screenshotProtectionChanged(newValue)
            }
        )
    }
}

struct EdgeDisplayRow: View {
    @ObservedObject var displayPicker: DisplayPickerViewModel

    var body: some View {
        MacRow(title: "Show Edge on") {
            Image(systemName: "display").foregroundStyle(MacSettingsTheme.text2)
        } trailing: {
            MacPopup(items: displayPicker.options.map { .init(value: $0.value, label: $0.label) },
                     selection: $displayPicker.selection, showsFeedback: true)
                .accessibilityLabel("Show Edge on")
        }
    }
}

@MainActor
struct EdgeBehaviorRows: View {
    @StateObject private var displayPicker = DisplayPickerViewModel()
    @ObservedObject private var displayPreferences: DisplayPreferences
    @State private var islandAutoHideEnabled: Bool
    private let islandIdlePreferences: IslandIdlePreferences

    init(displayPreferences: DisplayPreferences? = nil, islandIdlePreferences: IslandIdlePreferences? = nil) {
        self.displayPreferences = displayPreferences ?? .shared
        let idle = islandIdlePreferences ?? IslandIdlePreferences()
        self.islandIdlePreferences = idle
        _islandAutoHideEnabled = State(initialValue: idle.isEnabled)
    }

    var body: some View {
        Group {
            MacRow(title: "Show tools on hover", subtitle: "Also enables dropping audio files on Edge.") {
                MacSwitch(isOn: Binding(get: { !displayPreferences.hideIslandHoverWidgets },
                                        set: { displayPreferences.hideIslandHoverWidgets = !$0 }),
                          size: .compact, label: "Show tools on hover")
            }
            MacRowSeparator()
            MacRow(title: "Dim edge light when idle") {
                MacSwitch(isOn: islandAutoHideToggleBinding, size: .compact, label: "Dim edge light when idle")
            }
            MacRowSeparator()
            EdgeDisplayRow(displayPicker: displayPicker)
        }
        .onAppear { islandAutoHideEnabled = islandIdlePreferences.isEnabled }
        .onReceive(NotificationCenter.default.publisher(for: IslandIdlePreferences.didChangeNotification)) { _ in
            islandAutoHideEnabled = islandIdlePreferences.isEnabled
        }
    }

    /// Binding: persists to `IslandIdlePreferences` on every flip. The setter
    /// posts `didChangeNotification`, which the host observes to poke the live
    /// `IslandIdleController`.
    private var islandAutoHideToggleBinding: Binding<Bool> {
        Binding(
            get: { islandAutoHideEnabled },
            set: { newValue in
                islandAutoHideEnabled = newValue
                islandIdlePreferences.isEnabled = newValue
            }
        )
    }

}
