import SwiftUI

/// The same saved order as the Edge fan, including Settings if the user
/// chose it. Turning off a tool keeps its shortcut and search result.
// WHY: .project-docs/decisions/2026-11-24-hover-notify-monitor-screens.md
// WHY: .project-docs/decisions/2026-11-25-island-hover-reorder.md
@MainActor
struct HoverFeatureView: View {
    @ObservedObject var selection: SettingsWindowSelection
    @ObservedObject private var store: HoverLayoutStore
    @ObservedObject private var hotkeys: HotkeyPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(selection: SettingsWindowSelection, environment: FeaturesEnvironment) {
        self.selection = selection
        self.store = environment.hoverStore
        self.hotkeys = environment.hotkeys
    }

    static let about = "Hover over the edge light to see your tools. Drag a tool there to reorder it, "
        + "or right-click a row here to move it. Hiding a tool keeps it in search and preserves its assigned hotkey."

    var body: some View {
        ScrollViewReader { reader in
            tools
                .onChange(of: selection.focusedTool, initial: true) { _, tool in
                    guard let tool else { return }
                    reader.scrollTo(tool, anchor: .center)
                    selection.focusedTool = nil
                }
        }
    }

    private var tools: some View {
        let layout = HoverToolLayout(slots: store.edgeTools)
        let info = FeatureCatalog.info(for: .hover)
        return FeatureScreenScaffold {
            FeatureScreenHeader(info: info, about: Self.about) {
                selection.shownFeature = nil
            }
            if info.video?.showsRetiredControls != true {
                FeatureVideoStrip(info: info)
            }
            if !layout.inIsland.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    MacGroupTitle(title: "In Edge", trailing: HoverToolLayout.countText(layout.inIsland.count))
                    MacCard {
                        ForEach(Array(layout.inIsland.enumerated()), id: \.element) { index, tool in
                            if index > 0 { MacRowSeparator() }
                            row(tool, isOn: true, layout: layout)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                MacGroupTitle(title: layout.inIsland.isEmpty ? "Tools" : "More tools",
                              trailing: layout.offIsland.isEmpty ? nil : "Off")
                MacCard {
                    if layout.offIsland.isEmpty {
                        Text("Every tool is in Edge.")
                            .font(.system(size: 12))
                            .foregroundStyle(MacSettingsTheme.text2)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 14)
                    } else {
                        ForEach(Array(layout.offIsland.enumerated()), id: \.element) { index, tool in
                            if index > 0 { MacRowSeparator() }
                            row(tool, isOn: false, layout: layout)
                        }
                    }
                }
            }
        }
    }

    private func row(_ tool: HoverTool, isOn: Bool, layout: HoverToolLayout) -> some View {
        HoverToolRow(
            tool: tool,
            isOn: isOn,
            shortcut: hotkeys.toolShortcuts[tool]?.contents ?? [],
            hotkeys: hotkeys,
            canMoveUp: layout.canMoveUp(tool),
            canMoveDown: layout.canMoveDown(tool),
            setOn: { on in withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { layout.set(tool, on: on, in: store) } },
            move: { step in withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { layout.move(tool, by: step, in: store) } },
            destination: destination(for: tool)
        )
        .id(tool)
    }

    /// Only a click may open the Help Center. Links just reveal the row.
    // WHY: .project-docs/decisions/2026-11-26-every-feature-in-features.md
    private func destination(for tool: HoverTool) -> HoverToolRow.Destination? {
        switch tool {
        case .notifs: return .init(title: "Customize") { selection.shownFeature = .notify }
        case .monitor: return .init(title: "Customize") { selection.shownFeature = .monitor }
        case .translate, .subtitles: return .init(title: "Set up") { selection.open(.translateSubtitles) }
        case .screenshot: return .init(title: "Set up") { selection.open(.screenshots) }
        // Drop's mode, languages and words are on Drop's screen.
        case .dropMode, .vocab, .filler, .inputLang, .outputLang:
            return .init(title: "Drop settings") { selection.open(.drop) }
        case .meetingRecord, .notes: return .init(title: "Meeting Notes settings") { selection.open(.meetings) }
        case .hotkeys: return .init(title: "Configure hotkeys") { selection.select(.hotkeys) }
        case .help: return .init(title: "Open Help Center") { NSWorkspace.shared.open(BuildConfig.helpCenterURL) }
        case .quit, .settings: return nil
        default:
            if let feature = Self.feature(for: tool) {
                return .init(title: "\(FeatureCatalog.info(for: feature).name) settings") { selection.open(feature) }
            }
            return nil
        }
    }

    /// The feature whose own screen shows this island tool (Subtitles is
    /// Translate & Subtitles', the second of its tools).
    static func feature(for tool: HoverTool) -> AppFeature? {
        switch tool {
        case .layoutSwitch: return .layoutSwitch
        case .dropMode, .vocab, .filler, .inputLang, .outputLang: return .drop
        case .meetingRecord, .notes: return .meetings
        default: break
        }
        return FeatureCatalog.all.first { info in
            if case .islandTools(let tools) = info.activation { return tools.contains(tool) }
            return false
        }?.feature
    }
}

/// Every tool appears once, in saved order if enabled or catalog order otherwise.
struct HoverToolLayout: Equatable {
    let inIsland: [HoverTool]
    let offIsland: [HoverTool]

    init(slots: [HoverTool]) {
        inIsland = slots
        offIsland = HoverTool.allCases.filter { !slots.contains($0) }
    }

    static func countText(_ count: Int) -> String {
        count == 1 ? "1 tool" : "\(count) tools"
    }

    func canMoveUp(_ tool: HoverTool) -> Bool {
        guard let index = inIsland.firstIndex(of: tool) else { return false }
        return index > 0
    }

    func canMoveDown(_ tool: HoverTool) -> Bool {
        guard let index = inIsland.firstIndex(of: tool) else { return false }
        return index < inIsland.count - 1
    }

    @MainActor
    func set(_ tool: HoverTool, on: Bool, in store: HoverLayoutStore) {
        guard store.edgeTools.contains(tool) != on else { return }
        store.toggleEdgeTool(tool)
    }

    /// One place up (-1), down (+1), or to the top (`Int.min`).
    @MainActor
    func move(_ tool: HoverTool, by step: Int, in store: HoverLayoutStore) {
        guard let index = inIsland.firstIndex(of: tool) else { return }
        let target = step == .min ? 0 : index + step
        guard inIsland.indices.contains(target) else { return }
        let window = EdgeFanWindow(selection: inIsland, recording: false, offset: 0)
        store.moveEdgeTool(tool, to: inIsland[target], in: window)
    }
}

/// One tool: its mark, name and what it does, its shortcut, and the switch
/// that shows it in the island. The chevron opens
/// the shortcut editor and the way to the tool's own settings.
@MainActor
struct HoverToolRow: View {
    struct Destination {
        let title: String
        let open: () -> Void
    }

    let tool: HoverTool
    let isOn: Bool
    let shortcut: [KeycapContent]
    let hotkeys: HotkeyPreferences
    let canMoveUp: Bool
    let canMoveDown: Bool
    let setOn: (Bool) -> Void
    let move: (Int) -> Void
    let destination: Destination?
    @State private var expanded = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var chevronFocused: Bool

    private var info: HoverToolInfo { HoverToolRegistry.info(for: tool) }

    private var description: String {
        tool.isComingSoon ? "\(info.description). \(CalendarAvailability.message)" : info.description
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                summary
                Spacer(minLength: 10)
                if !shortcut.isEmpty {
                    FeatureShortcutKeys(contents: shortcut)
                }
                Button { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() } } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MacButtonInteractionStyle(focused: chevronFocused))
                .focused($chevronFocused)
                .help(expanded ? "Hide shortcut and options" : "Shortcut and options")
                .accessibilityLabel(expanded ? "Hide \(info.title) shortcut and options" : "\(info.title) shortcut and options")
                MacSwitch(isOn: Binding(get: { isOn }, set: { setOn($0) }),
                          isEnabled: isOn || !tool.isComingSoon, label: "Show \(info.title) in Edge")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 50)
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ToolboxHotkeyBlock(tool: tool, preferences: hotkeys)
                    if let destination {
                        MacButton(title: destination.title, style: .ghost, action: destination.open)
                            .fixedSize()
                            .accessibilityLabel("\(destination.title): \(info.title)")
                    }
                }
                .padding(.leading, 53)
                .padding(.trailing, 14)
                .padding(.bottom, 12)
            }
        }
        .background(hovering ? MacSettingsTheme.hover.opacity(0.35) : Color.clear)
        .onHover { hovering = $0 }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(info.title)
        .accessibilityValue(isOn ? "In Edge" : "Off")
        .accessibilityActions {
            if canMoveUp {
                Button("Move up") { move(-1) }
                Button("Move to top") { move(.min) }
            }
            if canMoveDown {
                Button("Move down") { move(1) }
            }
        }
    }

    /// Mark and words.
    private var summary: some View {
        HStack(spacing: 11) {
            ZStack {
                Circle().fill(MacSettingsTheme.hover).frame(width: 28, height: 28)
                Image(systemName: info.sfSymbol)
                    .font(.system(size: 12.5))
                    .foregroundStyle(isOn ? MacSettingsTheme.text : MacSettingsTheme.text2)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(info.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text)
                    if let badge = tool.comingSoonBadge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                }
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if isOn {
            Button("Move Up") { move(-1) }.disabled(!canMoveUp)
            Button("Move Down") { move(1) }.disabled(!canMoveDown)
            Button("Move to Top") { move(.min) }.disabled(!canMoveUp)
            Divider()
            Button("Remove from Edge") { setOn(false) }
        } else {
            Button("Add to Edge") { setOn(true) }.disabled(tool.isComingSoon)
        }
    }
}
