import AppKit
import SwiftUI

// Unpinning a tool from the drawer and adding one back from More.
// WHY: .project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md

/// Keeps the drawer open after its tools changed. Removing a tile (by
/// throwing it out or from its menu), adding one from More or opening a
/// tool's menu changes the drawer's size or takes the pointer elsewhere, so
/// the pointer can end up outside the new hover zone without the person
/// meaning to leave. After such an edit the drawer closes only on a click
/// outside it (or Escape), or once the pointer has been outside, come back
/// in and left again. A pointer that was inside at the edit has to leave and
/// re-enter first: a hover edge the edit itself caused (a tile vanishing
/// under it, the menu closing over it) never counts as the return.
// WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md
struct IslandHoverEditHold: Equatable {
    enum Phase: Equatable {
        /// No edit to protect; the normal hover rules apply.
        case free
        /// Edited with the pointer over the hover; waiting for it to leave.
        case held
        /// The pointer is outside after the edit; waiting for it to return.
        case away
        /// The pointer came back after the edit; the next leave releases.
        case reentered
    }

    private(set) var phase: Phase = .free

    var holdsDrawer: Bool { phase != .free }

    /// The tools changed (or a tool's menu opened or closed), with the
    /// pointer over the hover or not.
    mutating func edited(pointerInside: Bool) { phase = pointerInside ? .held : .away }

    /// The pointer is, or is not, over the island and its drawer.
    mutating func pointer(inside: Bool) {
        switch phase {
        case .free: break
        case .held: if !inside { phase = .away }
        case .away: if inside { phase = .reentered }
        case .reentered: if !inside { phase = .free }
        }
    }

    /// A click outside, Escape, or the drawer closed for another reason.
    mutating func release() { phase = .free }
}

/// What a right-click or Control-click on a tool offers.
enum IslandHoverToolMenu {
    enum Item: Equatable {
        case setHotkey(HoverTool)
        case bindHotkey(HoverTool)
        case remove(HoverTool)
        case add(HoverTool)
        /// Settings is the way back to every tool; shown disabled.
        case settingsStays

        var title: String {
            switch self {
            case .setHotkey: return "Set Hotkey"
            case .bindHotkey: return "Bind Hotkey"
            case .remove: return "Remove from Hover"
            case .add: return "Add to Hover"
            case .settingsStays: return "Settings always stays in Hover"
            }
        }

        var isEnabled: Bool {
            if case .bindHotkey(let tool) = self { return !tool.isComingSoon }
            return self != .settingsStays
        }
    }

    static func items(for target: IslandHoverHitTargetID, slots: [HoverTool]) -> [Item] {
        guard let tool = target.tool else { return [] }
        switch target.surface {
        case .tile:
            guard slots.contains(tool) else { return [] }
            return [.setHotkey(tool), HoverLayoutStore.canUnpin(tool) ? .remove(tool) : .settingsStays]
        case .moreTools:
            return HoverLayoutStore.canUnpin(tool) && !slots.contains(tool) ? [.bindHotkey(tool), .add(tool)] : []
        default:
            return []
        }
    }

    @MainActor
    @discardableResult
    static func perform(_ item: Item, bridge: IslandHoverHitBridge) -> Bool {
        switch item {
        case .setHotkey(let tool): return bridge.editHotkey(for: tool)
        case .bindHotkey(let tool): return bridge.editHotkey(for: tool, in: .moreTools)
        case .remove(let tool): return bridge.unpin(tool)
        case .add(let tool): return bridge.pin(tool)
        case .settingsStays: return false
        }
    }

    @MainActor
    static func menu(for items: [Item], bridge: IslandHoverHitBridge) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            menu.addItem(IslandHoverToolMenuItem(item: item) { [weak bridge] in
                guard let bridge else { return }
                perform(item, bridge: bridge)
            })
        }
        return menu
    }
}

/// An NSMenuItem that runs a closure; the island has no responder chain to
/// carry an action to.
final class IslandHoverToolMenuItem: NSMenuItem {
    private let run: () -> Void

    convenience init(item: IslandHoverToolMenu.Item, run: @escaping () -> Void) {
        self.init(title: item.title, enabled: item.isEnabled, run: run)
    }

    init(title: String, enabled: Bool = true, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { run() }
}

/// Geometry of the More section; the drawer height and the AppKit hover band
/// both read it.
enum IslandHoverMoreToolsLayout {
    static let rowHeight: CGFloat = 30
    static let rowSpacing: CGFloat = 6
    static let verticalInset: CGFloat = 8
    static let maxVisibleRows = 3
    /// "Every tool is in Hover." after the last one was added.
    static let emptyHeight: CGFloat = 40
    static let dividerHeight: CGFloat = 1

    static func rowCount(toolCount: Int) -> Int {
        toolCount <= 0 ? 0 : (toolCount - 1) / HoverLayoutStore.columns + 1
    }

    static func requiresScrolling(toolCount: Int, limit: Int = maxVisibleRows) -> Bool {
        rowCount(toolCount: toolCount) > limit
    }

    /// The scroll viewport of the rows (or the empty message).
    static func listHeight(toolCount: Int, limit: Int = maxVisibleRows) -> CGFloat {
        let rows = min(limit, rowCount(toolCount: toolCount))
        guard rows > 0 else { return emptyHeight }
        return CGFloat(rows) * rowHeight + CGFloat(rows - 1) * rowSpacing + verticalInset * 2
    }

    /// Everything the expanded section adds below the footer.
    static func sectionHeight(toolCount: Int, limit: Int = maxVisibleRows) -> CGFloat {
        dividerHeight + listHeight(toolCount: toolCount, limit: limit)
    }
}

/// The drawer's bottom strip as one button: the whole strip shows and hides
/// More tools. It reads the hovered tool's description while the pointer is
/// on a tile (the strip itself is then not under the pointer), otherwise
/// "More tools", with the chevron at the right.
// WHY: .project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md
@MainActor
struct IslandHoverMoreToolsStrip: View {
    let expanded: Bool
    /// The hovered tool's description, or nil.
    let description: String?
    var shortcut: HotkeyShortcut? = nil
    @ObservedObject var bridge: IslandHoverHitBridge
    let hitContext: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    static let title = "More tools"

    var body: some View {
        let pressed = bridge.pressedID == .moreToolsToggle
        Button(action: action) {
            HStack(spacing: 6) {
                Text(description ?? Self.title)
                    .font(.system(size: description == nil ? 11 : 12, weight: description == nil ? .medium : .regular))
                    .foregroundStyle(.white.opacity(description == nil ? (hovering || pressed ? 0.92 : 0.66) : 0.55))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: description)
                if let shortcut {
                    IslandHoverHotkeyHint(contents: shortcut.contents,
                        width: IslandHoverHotkeyHint.naturalWidth(shortcut.contents), saved: false)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(hovering || pressed ? 0.9 : 0.6))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.white.opacity(pressed ? 0.16 : (hovering ? 0.08 : 0)))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .islandHoverHitTarget(bridge: bridge, id: .moreToolsToggle, context: hitContext, action: action)
        .accessibilityLabel(Self.title)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows the tools that are not in Hover")
    }
}

/// The capsule runs the tool through the drawer's normal router. Only its
/// trailing button or the context menu changes the saved layout.
// WHY: docs/decisions/2026-12-16-more-tools-actions.md
@MainActor
struct IslandHoverMoreToolsSection: View {
    let tools: [HoverTool]
    var rowLimit = IslandHoverMoreToolsLayout.maxVisibleRows
    let panelWidth: CGFloat
    @ObservedObject var bridge: IslandHoverHitBridge
    let hitContext: String
    let mode: TranscriptionMode
    @Binding var hovered: IslandHoverHitTargetID?
    var shortcut: (HoverTool) -> HotkeyShortcut? = { _ in nil }
    let onActivate: (HoverTool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let emptyMessage = "Every tool is in Hover."

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: IslandHoverMoreToolsLayout.dividerHeight)
            Group {
                if tools.isEmpty {
                    Text(Self.emptyMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let rows = IslandHoverTileGridLayout(columnSpacing: IslandHoverControlsLayout.columnSpacing,
                                                         rowSpacing: IslandHoverMoreToolsLayout.rowSpacing,
                                                         rowHeight: IslandHoverMoreToolsLayout.rowHeight) {
                        ForEach(tools, id: \.self) { tool in
                            cell(tool)
                                .transition(IslandDropModeHoverPanel.tileTransition)
                        }
                    }
                    .padding(.horizontal, IslandHoverControlsLayout.horizontalInset)
                    .padding(.vertical, IslandHoverMoreToolsLayout.verticalInset)
                    // A scroll container only when the rows overflow; laid out
                    // directly it costs nothing extra per animation frame.
                    if IslandHoverMoreToolsLayout.requiresScrolling(toolCount: tools.count, limit: rowLimit) {
                        ScrollViewReader { scroll in
                            ScrollView(.vertical) { rows }
                                .scrollDisabled(bridge.hotkeyEditor != nil)
                                .onChange(of: bridge.hotkeyEditor?.tool) { _, tool in
                                    if let tool, tools.contains(tool) { scroll.scrollTo(tool) }
                                }
                        }
                    } else {
                        rows.frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            .frame(height: IslandHoverMoreToolsLayout.listHeight(toolCount: tools.count, limit: rowLimit))
            .clipped()
            // Measure the clipped viewport, never the whole scrolling list.
            .islandHoverHitRegion(bridge: bridge, surface: .moreTools)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(IslandHoverMoreToolsStrip.title)
    }

    private func cell(_ tool: HoverTool) -> some View {
        let width = IslandHoverControlsLayout.tileWidth(panelWidth: panelWidth)
        let editing = bridge.hotkeyEditor?.tool == tool
        return ZStack {
            if let editor = bridge.hotkeyEditor, editing {
                let column = (tools.firstIndex(of: tool) ?? 0) % HoverLayoutStore.columns
                IslandHoverHotkeyCell(editor: editor, bridge: bridge, context: hitContext,
                                      width: width, expandLeft: column == HoverLayoutStore.columns - 1)
                    .transition(.opacity)
            } else {
                IslandHoverMoreToolRow(tool: tool, width: width, bridge: bridge, hitContext: hitContext,
                                       mode: mode, hovered: $hovered, shortcut: shortcut(tool), onActivate: onActivate)
                    .disabled(bridge.hotkeyEditor != nil)
                    .accessibilityHidden(bridge.hotkeyEditor != nil)
                    .transition(.opacity)
            }
        }
        .animation(IslandHoverHotkeyCell.transitionAnimation(reduceMotion: reduceMotion), value: editing)
        .zIndex(editing ? 1 : 0)
    }
}

/// Reserve the full pin target before fitting the label. Longer names use
/// two whole words on separate lines, or a smaller symbol for a single word.
struct IslandHoverMoreToolMetrics {
    let pinWidth: CGFloat
    let iconSize: CGFloat
    let title: String
    static let spacing: CGFloat = 3
    static let leading: CGFloat = 6

    init(width: CGFloat, title: String) {
        // Fractional column positions can round a target down by one pixel.
        pinWidth = width >= 108 ? 27 : 25
        let available = width - pinWidth - Self.leading - Self.spacing
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let wrap = title.contains(" ") && textWidth + 13 > ceil(available)
        self.title = wrap ? title.replacingOccurrences(of: " ", with: "\n") : title
        let preferred: CGFloat = width >= 108 ? 18 : 16
        iconSize = wrap ? preferred : min(preferred, max(13, floor(available - textWidth)))
    }
}

@MainActor
private struct IslandHoverMoreToolRow: View {
    @Environment(\.islandEdgeStyle) private var edge
    let tool: HoverTool
    let width: CGFloat
    let bridge: IslandHoverHitBridge
    let hitContext: String
    let mode: TranscriptionMode
    @Binding var hovered: IslandHoverHitTargetID?
    let shortcut: HotkeyShortcut?
    let onActivate: (HoverTool) -> Void
    @FocusState private var focused: IslandHoverHitTargetID?

    var body: some View {
        let info = HoverToolRegistry.info(for: tool)
        let metrics = IslandHoverMoreToolMetrics(width: width, title: info.title)
        let open = IslandHoverHitTargetID(surface: .moreTools, tool: tool)
        let pin = IslandHoverHitTargetID(pin: tool)
        let smartOnly = tool == .outputLang && mode == .fast
        let hint = smartOnly ? IslandOutputLanguageControl.smartOnlyNotice : info.description
        let spoken = shortcut.map { " Hotkey \(HotkeySettingRow.spokenKeys($0.contents))" } ?? ""
        HStack(spacing: 0) {
            button(open, width: width - metrics.pinWidth, action: {
                // A just-pinned row can still be fading out in this grid.
                guard bridge.layoutStore?.slots.contains(tool) != true else { return }
                onActivate(tool)
            }) {
                HStack(spacing: IslandHoverMoreToolMetrics.spacing) {
                    Image(systemName: edge ? tool.edgeSymbol(mode: mode) : info.sfSymbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: metrics.iconSize, height: metrics.iconSize)
                    Text(metrics.title)
                        .font(.system(size: metrics.title.contains("\n") ? 10.5 : 11, weight: .medium))
                        .multilineTextAlignment(.leading)
                        .lineLimit(metrics.title.contains("\n") ? 2 : 1)
                        .minimumScaleFactor(0.82)
                }
                .padding(.leading, IslandHoverMoreToolMetrics.leading)
                .opacity(smartOnly ? 0.62 : 1)
            }
            .accessibilityActions {
                Button("Bind Hotkey") { bridge.editHotkey(for: tool, in: .moreTools) }
            }
            .disabled(tool.isComingSoon)
            .accessibilityLabel(info.title)
            .accessibilityHint(hint + spoken)

            button(pin, width: metrics.pinWidth, action: { bridge.pin(tool) }) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 17, height: 17)
            }
            .accessibilityLabel("Add \(info.title) to Hover")
        }
        .background {
            if edge {
                EdgeControlSurface(radius: 9)
            } else {
                Capsule().fill(.white.opacity(0.085))
            }
        }
        .clipShape(edge ? AnyShape(RoundedRectangle(cornerRadius: 9)) : AnyShape(Capsule()))
        .accessibilityElement(children: .contain)
    }

    private func button<Label: View>(_ id: IslandHoverHitTargetID, width: CGFloat,
                                    action: @escaping () -> Void,
                                    @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .frame(width: width, height: IslandHoverMoreToolsLayout.rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(MoreActionStyle(id: id, hovered: $hovered, focused: focused == id))
        .focused($focused, equals: id)
        .islandHoverHitTarget(bridge: bridge, id: id, context: hitContext, action: action)
    }

    private struct MoreActionStyle: ButtonStyle {
        let id: IslandHoverHitTargetID
        @Binding var hovered: IslandHoverHitTargetID?
        let focused: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.islandHoverNativePressed) private var nativePressed
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            let pressing = enabled && (configuration.isPressed || nativePressed)
            let inside = enabled && hovered == id
            let leading: CGFloat = id.isPin ? 3 : 15
            let trailing: CGFloat = id.isPin ? 15 : 3
            let inverted = id.isPin && (inside || pressing || (enabled && focused))
            let tint: Color = inverted ? .black.opacity(0.84) : .white.opacity(enabled ? 0.97 : 0.42)
            let surface: Color = pressing ? .black.opacity(0.24) : .white.opacity(inside ? 0.09 : 0)
            let diskOpacity: Double = pressing ? 0.72 : inverted ? 0.95 : 0.14
            configuration.label
                .foregroundStyle(tint)
                .background {
                    if id.isPin {
                        Circle().fill(.white.opacity(diskOpacity))
                            .frame(width: 17, height: 17)
                    }
                }
                .background(surface)
                .overlay {
                    if enabled && focused {
                        UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                               bottomTrailingRadius: trailing, topTrailingRadius: trailing)
                            .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
                .onHover(perform: updateHover)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: inside)
        }

        private func updateHover(_ inside: Bool) {
            if inside && enabled { hovered = id }
            else if hovered == id { hovered = nil }
        }
    }
}
