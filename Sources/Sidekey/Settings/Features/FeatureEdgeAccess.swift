import SwiftUI

/// Edge and Settings edit the same membership and the same optional binding.
/// A shortcut is still useful when the tool is absent from the panel.
// WHY: .project-docs/decisions/2026-12-28-settings-overview.md
@MainActor
struct FeatureEdgeAccess: View {
    static let groupHint = "Show or hide them in Edge. Their shortcuts still work when hidden."

    private let tools: [HoverTool]
    private let mode: TranscriptionMode
    private let catalog: Bool
    @ObservedObject private var selection: SettingsWindowSelection
    @ObservedObject private var store: HoverLayoutStore
    @ObservedObject private var hotkeys: HotkeyPreferences
    @State private var ordered: [HoverTool] = []

    init(_ page: SettingsPage, context: FeatureScreenContext) {
        tools = page.tools
        mode = context.snapshot.dropMode
        catalog = page == .edgeShortcuts
        selection = context.selection
        store = context.environment.hoverStore
        hotkeys = context.environment.hotkeys
    }

    var body: some View {
        let visible = catalog ? (ordered.isEmpty ? EdgeShortcutPicker.choices(store.edgeTools) : ordered) : tools
        let bindings = hotkeys.configuration.edgeBindings(unavailable: hotkeys.unavailableToolShortcuts)
        let layout = HoverToolLayout(slots: store.edgeTools)
        if !visible.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if visible.count > 1 {
                    MacGroupTitle(title: "Show in Edge", trailing: "Shortcut")
                        .accessibilityHint(Self.groupHint)
                }
                MacCard {
                    ForEach(visible, id: \.self) { tool in
                        if tool != visible.first { MacRowSeparator() }
                        EdgeAccessRow(tool: tool, title: tool.edgeTitle(mode: mode), symbol: tool.edgeSymbol(mode: mode),
                                      single: visible.count == 1, catalog: catalog, layout: layout, store: store,
                                      hotkeys: hotkeys, binding: bindings[tool], open: selection.follow) { step in
                            layout.move(tool, by: step, in: store)
                            ordered = EdgeShortcutPicker.choices(store.edgeTools)
                        }
                        .id(tool)
                    }
                }
            }
            .onAppear {
                if catalog, ordered.isEmpty { ordered = EdgeShortcutPicker.choices(store.edgeTools) }
            }
        }
    }
}

@MainActor
private struct EdgeAccessRow: View {
    let tool: HoverTool
    let title: String
    let symbol: String
    let single: Bool
    let catalog: Bool
    let layout: HoverToolLayout
    let store: HoverLayoutStore
    let hotkeys: HotkeyPreferences
    let binding: HotkeyShortcut?
    let open: (SettingsPage) -> Void
    let move: (Int) -> Void
    @State private var editor: IslandHoverHotkeyEditor?
    @FocusState private var focus: Control?
    private enum Control { case pin, shortcut, destination, reorder }

    private var included: Bool { layout.inIsland.contains(tool) }
    private var unavailable: Bool { hotkeys.unavailableToolShortcuts.contains(tool) }
    private var locked: Bool { tool.isComingSoon }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                membership
                if catalog, included, layout.inIsland.count > 1 {
                    Menu { moves } label: {
                        Image(systemName: "arrow.up.arrow.down").frame(width: 24, height: 26)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Move \(title)")
                    .help("Move \(title) in Edge")
                }
                if single { Divider().frame(height: 22) }
                shortcut
                if catalog, let target = SettingsPage.destination(for: tool) {
                    let hint = target == .help ? "Open the Whytap Help Center in your browser" : "Open \(target.title) settings"
                    Button { open(target) } label: {
                        Image(systemName: target == .help ? "arrow.up.right" : "chevron.forward")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .frame(width: 27, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(MacButtonInteractionStyle(focused: focus == .destination))
                    .focused($focus, equals: .destination)
                    .accessibilityLabel(hint)
                    .help(hint)
                } else if catalog {
                    Color.clear.frame(width: 27, height: 1).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            if let editor {
                EdgeShortcutDraft(editor: editor, current: hotkeys.toolShortcuts[tool])
                    .padding(.horizontal, 14).padding(.bottom, 12)
            } else if unavailable || locked {
                Text(locked ? CalendarAvailability.message : "Shortcut unavailable. Choose another combination.")
                    .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .onDisappear { editor?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in editor?.cancel() }
    }

    private var membership: some View {
        Button {
            editor?.cancel()
            layout.set(tool, on: !included, in: store)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: included ? "checkmark.circle.fill" : "plus.circle")
                    .foregroundStyle(included ? MacSettingsTheme.accent : MacSettingsTheme.text2)
                    .font(.system(size: 18, weight: .medium))
                if !single {
                    Image(systemName: symbol).font(.system(size: 14))
                        .frame(width: 18).foregroundStyle(MacSettingsTheme.text2)
                }
                Text(single ? "Show in Edge" : title)
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(MacSettingsTheme.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focus == .pin))
        .focused($focus, equals: .pin)
        .disabled(locked && !included)
        .opacity(locked && !included ? 0.45 : 1)
        .accessibilityLabel("Show \(title) in Edge")
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(included ? "On" : "Off")
        .help(included ? "Remove from Edge and keep the shortcut" : "Add to Edge")
        .contextMenu { if catalog && included { moves } }
        .accessibilityActions { if catalog && included { moves } }
    }

    @ViewBuilder private var moves: some View {
        if layout.canMoveUp(tool) {
            Button("Move up") { move(-1) }
            Button("Move to top") { move(.min) }
        }
        if layout.canMoveDown(tool) { Button("Move down") { move(1) } }
    }

    private var shortcut: some View {
        let displayed = unavailable ? hotkeys.toolShortcuts[tool] : binding
        let spoken = displayed.map { HotkeySettingRow.spokenKeys($0.contents) } ?? "Not set"
        return Button {
            if let editor {
                editor.cancel()
            } else {
                let draft = IslandHoverHotkeyEditor(tool: tool, surface: .edgeShortcuts, preferences: hotkeys) {
                    editor = nil
                }
                editor = draft
                draft.start(monitorsEvents: true)
            }
        } label: {
            HStack(spacing: 9) {
                if single {
                    Text("Shortcut").font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
                }
                if let displayed {
                    HotkeyHintView(contents: displayed.contents, style: .keycaps, size: .compact)
                } else {
                    Image(systemName: "keyboard").font(.system(size: 16))
                        .frame(width: 26).foregroundStyle(MacSettingsTheme.text2)
                }
            }
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(minWidth: single ? 0 : 74, minHeight: 36, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(MacButtonInteractionStyle(focused: focus == .shortcut || editor != nil))
        .focused($focus, equals: .shortcut)
        .disabled(locked)
        .opacity(locked ? 0.45 : 1)
        .accessibilityLabel("Edit \(title) shortcut")
        .accessibilityValue(spoken)
        .help("Edit \(title) shortcut")
    }
}

/// The same recorder and conflict checks as the live Edge shortcut picker.
/// Clearing an optional shortcut must never modify the primary Record binding.
@MainActor
private struct EdgeShortcutDraft: View {
    @ObservedObject var editor: IslandHoverHotkeyEditor
    let current: HotkeyShortcut?
    @State private var clearError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if editor.keys.isEmpty {
                    Text(editor.tool == .meetingRecord && current == nil
                         ? "Press an extra shortcut for Record" : "Press a shortcut")
                        .font(.system(size: 13, weight: .medium))
                } else {
                    HotkeyHintView(contents: editor.keys, style: .keycaps, size: .compact)
                }
                Spacer(minLength: 0)
                if let current {
                    MacButton(title: "Clear", style: .ghost) {
                        guard editor.preferences.toolShortcuts[editor.tool] == current else { editor.cancel(); return }
                        switch editor.preferences.assignToolShortcut(nil, to: editor.tool) {
                        case .saved, .unchanged: editor.cancel()
                        default: clearError = true
                        }
                    }
                }
                MacButton(title: "Cancel") { editor.cancel() }
                    .overlay { focusRing(editor.focused == .cancel) }
                MacButton(title: "Save", style: .primary, isEnabled: editor.canConfirm) { editor.perform(.confirm) }
                    .overlay { focusRing(editor.focused == .confirm) }
            }
            if let warning = editor.warning ?? (clearError ? "Couldn’t clear this shortcut." : nil) {
                Text(warning).font(.system(size: 12)).foregroundStyle(MacSettingsTheme.red)
            }
        }
    }

    @ViewBuilder private func focusRing(_ visible: Bool) -> some View {
        if visible {
            RoundedRectangle(cornerRadius: 7).stroke(MacSettingsTheme.accent, lineWidth: 2)
                .padding(-2).allowsHitTesting(false)
        }
    }
}
