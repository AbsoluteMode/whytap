import AppKit
import SwiftUI

extension HotkeyConfiguration {
    func edgeBindings(unavailable: Set<HoverTool> = []) -> [HoverTool: HotkeyShortcut] {
        var result = toolShortcuts.filter { !unavailable.contains($0.key) }
        if result[.meetingRecord] == nil { result[.meetingRecord] = meetingRecordShortcut }
        return result
    }
}

struct EdgeShortcutLabel: Equatable {
    static let fontSize: CGFloat = 12
    static let inset: CGFloat = 10
    static let gap: CGFloat = 6
    static let icon: CGFloat = 15
    let shortcut: HotkeyShortcut?
    let title: String
    let width: CGFloat
    let capsWidth: CGFloat

    @MainActor
    init(tool: HoverTool, mode: TranscriptionMode, recording: Bool, shortcut: HotkeyShortcut?, query: String = "") {
        self.shortcut = shortcut
        let stopping = tool == .meetingRecord && recording
        if tool == .screenshot && IslandHoverToolSearch.isCopyTextQuery(query) {
            title = IslandHoverToolSearch.resultLabel(for: tool, query: query).title
        } else {
            title = stopping ? "Stop 00:00" : tool.edgeTitle(mode: mode)
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .medium)
        let labels = stopping ? ["00:00", "Stop"] : [title]
        let text = labels.reduce(CGFloat.zero) { $0 + ceil(($1 as NSString).size(withAttributes: [.font: font]).width) }
        capsWidth = shortcut.map { EdgeShortcutKeys.width($0) } ?? 0
        let meter = stopping ? EdgeMeetingMeter.width + 2 * Self.gap : 0
        width = 2 * Self.inset + Self.icon + Self.gap + text + meter + (capsWidth > 0 ? Self.gap + capsWidth : 0)
    }
}

struct EdgeShortcutKeys: View {
    let shortcut: HotkeyShortcut

    private static func hint(_ shortcut: HotkeyShortcut) -> HotkeyHintView {
        let keys = IslandHoverHotkeyHint.compactKeys(shortcut.contents).map { key -> KeycapContent in
            guard case .prefixedGlyph(let side, let glyph, let spoken) = key else { return key }
            return .prefixedGlyph(prefix: side.prefix(1).uppercased(), glyph: glyph, accessibilityLabel: spoken)
        }
        return HotkeyHintView(contents: keys, style: .graphite, size: .compact)
    }

    static func width(_ shortcut: HotkeyShortcut) -> CGFloat {
        min(82, ceil(hint(shortcut).graphiteCapsWidth))
    }

    var body: some View {
        let hint = Self.hint(shortcut)
        let width = Self.width(shortcut)
        hint.fixedSize()
            .environment(\.colorScheme, .dark)
            .scaleEffect(min(1, width / max(1, hint.graphiteCapsWidth)))
            .frame(width: width, height: 16)
            .allowsHitTesting(false)
    }
}
