import SwiftUI

/// The order stays fixed for the duration of a visit, including when a
/// shortcut is removed. Only the explicit keyboard button starts recording.
struct EdgeShortcutPicker: View {
    static let height: CGFloat = 340
    private static let rowHeight: CGFloat = 36

    @ObservedObject var store: HoverLayoutStore
    @ObservedObject var hotkeys: HotkeyPreferences
    @ObservedObject var bridge: IslandHoverHitBridge
    let mode: TranscriptionMode
    let context: String
    let width: CGFloat
    let done: () -> Void
    @State private var ordered: [HoverTool] = []

    static func choices(_ pinned: [HoverTool]) -> [HoverTool] {
        pinned + HoverTool.allCases.filter { !pinned.contains($0) }.sorted {
            HoverToolRegistry.info(for: $0).title.localizedStandardCompare(HoverToolRegistry.info(for: $1).title) == .orderedAscending
        }
    }

    var body: some View {
        let bindings = hotkeys.configuration.edgeBindings(unavailable: hotkeys.unavailableToolShortcuts)
        let choices = ordered.isEmpty ? Self.choices(store.edgeTools) : ordered
        VStack(spacing: 0) {
            header.frame(height: 42)
            Divider().overlay(.white.opacity(0.10))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(choices, id: \.self) { tool in
                            row(tool, shortcut: bindings[tool])
                                .frame(height: Self.rowHeight)
                                .id(tool)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
                .scrollDisabled(bridge.hotkeyEditor != nil)
                .onChange(of: bridge.hotkeyEditor?.tool, initial: true) { _, tool in
                    if let tool { reader.scrollTo(tool, anchor: .center) }
                }
                .task {
                    // Wait for the drawer to own the keyboard and finish installing
                    // its normal recorder. The context menu has released tracking.
                    guard let requested = bridge.requestedEdgeHotkey else { return }
                    await Task.yield()
                    guard !Task.isCancelled, bridge.requestedEdgeHotkey == requested else { return }
                    bridge.requestedEdgeHotkey = nil
                    bridge.editHotkey(for: requested, in: .edgeShortcuts)
                }
            }
        }
        .onAppear { ordered = choices }
        .islandHoverHitRegion(bridge: bridge, surface: .edgeShortcuts)
    }

    @ViewBuilder private var header: some View {
        if let editor = bridge.hotkeyEditor {
            IslandHoverHotkeyFooter(editor: editor)
        } else {
            HStack(spacing: 6) {
                if let notice = bridge.hotkeyNotice {
                    Text(notice)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                        .minimumScaleFactor(0.9)
                        .task(id: notice) {
                            do { try await Task.sleep(for: .seconds(4)) } catch { return }
                            bridge.clearHotkeyNotice()
                        }
                } else {
                    Text("Edge shortcuts")
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 4)
                Button(action: done) {
                    Text("Done")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(ShortcutButtonStyle(radius: 13))
                .islandHoverHitTarget(bridge: bridge, id: .finishEdgeSelection, context: context, action: done)
            }
            .foregroundStyle(.white)
            .padding(.leading, 17)
            .padding(.trailing, 11)
        }
    }

    @ViewBuilder private func row(_ tool: HoverTool, shortcut: HotkeyShortcut?) -> some View {
        let selected = store.edgeTools.contains(tool)
        let name = tool.edgeTitle(mode: mode)
        let toggle = { store.toggleEdgeTool(tool) }
        let edit: () -> Void = { bridge.editHotkey(for: tool, in: .edgeShortcuts) }
        if let editor = bridge.hotkeyEditor, editor.tool == tool {
            IslandHoverHotkeyCell(editor: editor, bridge: bridge, context: context, width: width - 32)
        } else {
            HStack(spacing: 4) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(selected ? Color(red: 0.52, green: 0.80, blue: 1) : .white.opacity(0.55))
                        Image(systemName: tool.edgeSymbol(mode: mode))
                            .frame(width: 17)
                            .foregroundStyle(.white.opacity(0.76))
                        Text(name)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(ShortcutButtonStyle())
                .islandHoverHitTarget(bridge: bridge, id: .init(edgePin: tool), context: context, action: toggle)
                .accessibilityLabel(selected ? "Remove \(name) from Edge" : "Add \(name) to Edge")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(tool.isComingSoon && !selected)
                Button(action: edit) {
                    Group {
                        if let shortcut {
                            EdgeShortcutKeys(shortcut: shortcut)
                        } else {
                            Image(systemName: "keyboard")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.64))
                        }
                    }
                    .frame(minWidth: 42, minHeight: 30)
                    .padding(.horizontal, 5)
                }
                .buttonStyle(ShortcutButtonStyle())
                .islandHoverHitTarget(bridge: bridge, id: .init(surface: .edgeShortcuts, tool: tool),
                                      context: context, action: edit)
                .help(tool == .meetingRecord ? "Set extra hotkey for Record" : "Set hotkey for \(name)")
                .accessibilityLabel("Set hotkey for \(name)")
                .accessibilityValue(shortcut.map { HotkeySettingRow.spokenKeys($0.contents) } ?? "")
                .disabled(tool.isComingSoon)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .disabled(bridge.hotkeyEditor != nil)
            .accessibilityHidden(bridge.hotkeyEditor != nil)
        }
    }

    private struct ShortcutButtonStyle: ButtonStyle {
        var radius: CGFloat = 8
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @Environment(\.islandHoverNativePressed) private var pressed

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .background(MacButtonInteractionSurface(background: .clear, highlight: .white,
                    hovered: enabled && hovered, pressed: enabled && (pressed || configuration.isPressed),
                    focused: enabled && focused, enabled: enabled, cornerRadius: radius))
                .opacity(enabled ? 1 : 0.42)
                .onHover { hovered = enabled && $0 }
        }
    }
}
