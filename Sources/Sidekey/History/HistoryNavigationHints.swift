import SwiftUI

/// The tab arrows and the keyboard handler consult the same ordered sources.
/// Empty tabs remain reachable, just as they are with a pointer.
struct HistorySourceNavigation {
    let sources: [HistoryStripMode]
    let current: HistoryStripMode

    func neighbor(_ step: Int) -> HistoryStripMode? {
        guard let index = sources.firstIndex(of: current),
              sources.indices.contains(index + step) else { return nil }
        return sources[index + step]
    }
}

/// One passive, unframed glyph at a time. Using the bare tier keeps a key
/// press visible without adding a row of keycap backgrounds to the drawer.
struct HistoryNavigationHints: View {
    static let enter = KeycapContent.symbol("return", accessibilityLabel: "Return or keypad Enter")
    static let up = KeycapContent.symbol("arrow.up", accessibilityLabel: "Up arrow key")
    static let down = KeycapContent.symbol("arrow.down", accessibilityLabel: "Down arrow key")

    let key: KeycapContent
    let pressed: KeycapContent?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = pressed == key
        HotkeyHintView(contents: [key], style: .bare, size: .tiny)
            .fixedSize()
            .scaleEffect(active && !reduceMotion ? 1.76 : 1.43)
            .opacity(active ? 1 : 0.76)
            .colorMultiply(active ? Color(red: 0.56, green: 0.84, blue: 1) : .white)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: active)
            .frame(width: 13, height: 14)
            .allowsHitTesting(false)
    }
}
