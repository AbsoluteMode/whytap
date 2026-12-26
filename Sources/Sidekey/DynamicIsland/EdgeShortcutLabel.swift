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

    // Only catalog titles are cached, including both Screenshot labels.
    // Keep one shortcut per title. Rebinding replaces its measurement.
    @MainActor private static var measurements: [String: EdgeShortcutLabel] = [:]

    @MainActor
    init(tool: HoverTool, mode: TranscriptionMode, shortcut: HotkeyShortcut?, query: String = "") {
        let title: String
        if tool == .screenshot && IslandHoverToolSearch.isCopyTextQuery(query) {
            title = IslandHoverToolSearch.resultLabel(for: tool, query: query).title
        } else {
            title = tool.edgeTitle(mode: mode)
        }
        if let cached = Self.measurements[title], cached.shortcut == shortcut {
            self = cached
            return
        }
        self.title = title
        self.shortcut = shortcut
        let font = NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .medium)
        let text = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        capsWidth = shortcut.map { EdgeShortcutKeys.width($0) } ?? 0
        width = 2 * Self.inset + Self.icon + Self.gap + text + (capsWidth > 0 ? Self.gap + capsWidth : 0)
        Self.measurements[title] = self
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
        let intrinsic = hint.graphiteCapsWidth
        let width = min(82, ceil(intrinsic))
        hint.fixedSize()
            .environment(\.colorScheme, .dark)
            .scaleEffect(min(1, width / max(1, intrinsic)))
            .frame(width: width, height: 16)
            .allowsHitTesting(false)
    }
}
