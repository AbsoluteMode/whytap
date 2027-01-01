import SwiftUI

/// The selected suggestion cycles through its configured shortcuts every
/// three seconds. Only links and files offer Open. Multiple suggestions
/// also show the Up and Down bindings.
struct UsefulLinksRollingHintView: View {
    /// Number of items in the currently visible block. Drives both the
    /// hint set and the cycle length.
    let itemCount: Int
    /// Whether the currently selected item supports `open`. `false` for a copy
    /// item — the rolling hint then drops the "Open" entry from the cycle.
    let openAvailable: Bool
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var hotkeys: HotkeyPreferences
    @Environment(\.meetingLinkHint) private var openFirst
    @State private var appeared = Date()

    /// One full hint dwell. 3s reads as gentle and legible — slow enough
    /// that a glance lands on a stable label, fast enough that all four
    /// bindings cycle through inside a 12s exposure.
    static let cycleIntervalSeconds: Double = 3.0

    init(itemCount: Int, openAvailable: Bool = true, hotkeys: HotkeyPreferences? = nil) {
        self.itemCount = itemCount
        self.openAvailable = openAvailable
        _hotkeys = ObservedObject(wrappedValue: hotkeys ?? .shared)
    }

    var body: some View {
        let entries = Self.hints(
            forItemCount: itemCount,
            openAvailable: openAvailable,
            configuration: hotkeys.configuration,
            openFirst: openFirst
        )
        Group {
            if entries.isEmpty {
                // Defensive: parent view is gated on `selectedLink != nil`
                // but the empty case degenerates cleanly so a refactor of
                // the parent doesn't crash here.
                EmptyView()
            } else {
                ZStack(alignment: edge ? .trailing : .center) {
                    // Reserve the widest configured shortcut so the title never
                    // moves when Insert, Open and the navigation hints cycle.
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        hint(entry).hidden()
                    }
                    TimelineView(.periodic(from: .now, by: Self.cycleIntervalSeconds)) { context in
                        let index = Self.activeHintIndex(
                            at: context.date.timeIntervalSinceReferenceDate,
                            count: entries.count,
                            interval: Self.cycleIntervalSeconds,
                            startingAt: openFirst ? appeared.timeIntervalSinceReferenceDate : nil
                        )
                        ZStack {
                            hint(entries[index])
                                .id(index)
                                .transition(.opacity)
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: index)
                    }
                }
            }
        }
    }

    private func hint(_ entry: Hint) -> some View {
        HotkeyHintView(label: entry.label, contents: entry.contents,
                       style: edge ? .graphite : .keycaps, size: .compact, framedLabel: !edge)
    }

    /// One entry in the cycling sequence. Plain struct so the unit tests
    /// can pin the order / contents without depending on the SwiftUI
    /// rendering path.
    struct Hint: Equatable {
        let label: String
        let contents: [KeycapContent]
    }

    /// Hint set for a given item count and the selected item's open-
    /// availability. Pure function — the test suite pins both the contents and
    /// the order. `openAvailable == false` (a copy item) drops the "Open"
    /// entry so the chip never advertises an action the hotkey controller
    /// hasn't registered. Production callers only need to read
    /// `hints(forItemCount:openAvailable:)`; `activeHintIndex(at:)` and
    /// `cycleIntervalSeconds` are exposed for tests that pin the phase math.
    static func hints(forItemCount count: Int, openAvailable: Bool = true) -> [Hint] {
        hints(forItemCount: count, openAvailable: openAvailable, configuration: .defaults)
    }

    static func hints(
        forItemCount count: Int,
        openAvailable: Bool = true,
        configuration: HotkeyConfiguration,
        openFirst: Bool = false
    ) -> [Hint] {
        guard count > 0 else { return [] }
        var baseHints: [Hint] = [
            Hint(label: "Insert", contents: configuration.usefulLinksInsertShortcut.contents)
        ]
        // Open only cycles when the selected item supports it (link / path).
        if openAvailable {
            baseHints.append(
                Hint(label: "Open", contents: configuration.usefulLinksOpenShortcut.contents)
            )
            if openFirst { baseHints.swapAt(0, 1) }
        }
        guard count >= 2 else { return baseHints }
        return baseHints + [
            Hint(label: "Down", contents: configuration.usefulLinksNextShortcut.contents),
            Hint(label: "Up", contents: configuration.usefulLinksPreviousShortcut.contents)
        ]
    }

    /// Maps a wallclock timestamp into the active hint index for the
    /// current cycle. Floor-on-interval keeps each hint visible for
    /// exactly `interval` seconds without modulo flicker.
    /// Returns 0 when the hint list is empty so the caller can
    /// short-circuit before reading `hints[index]`.
    static func activeHintIndex(at time: Double, count: Int, interval: Double, startingAt start: Double? = nil) -> Int {
        guard count > 0, interval > 0 else { return 0 }
        let totalCycle = interval * Double(count)
        let elapsed = start.map { max(0, time - $0) } ?? time
        let modulated = elapsed.truncatingRemainder(dividingBy: totalCycle)
        let normalised = modulated < 0 ? modulated + totalCycle : modulated
        return min(count - 1, Int(floor(normalised / interval)))
    }
}

extension EnvironmentValues {
    /// Used only by the selected meeting row. Show Open before Insert.
    @Entry var meetingLinkHint = false
}
