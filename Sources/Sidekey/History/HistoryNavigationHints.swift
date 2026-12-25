import SwiftUI

/// Passive hints for History's existing local key monitor. The arrows are
/// alternatives, not a chord. Return and keypad Enter share a single cap.
struct HistoryNavigationHints: View {
    static let enter = KeycapContent.symbol("return", accessibilityLabel: "Return or keypad Enter")
    let headerActive: Bool
    let hasRows: Bool
    let canPaste: Bool
    let hasMarks: Bool
    let pressed: KeycapContent?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: headerActive && hasMarks && canPaste ? 8 : 14) {
            if headerActive {
                action("Sources", HotkeyGlyph.chevronLeft, HotkeyGlyph.chevronRight)
                if hasRows {
                    // An Up from row one lands on the tabs immediately. Finish
                    // its pulse in the same slot without shifting the labels.
                    action("Preview", pressed == HotkeyGlyph.chevronUp ? HotkeyGlyph.chevronUp : HotkeyGlyph.chevronDown)
                        .accessibilityLabel("Preview, Down arrow key")
                }
                if canPaste && hasMarks {
                    action("Paste", Self.enter)
                }
            } else {
                action("Preview", HotkeyGlyph.chevronUp, HotkeyGlyph.chevronDown)
                if canPaste {
                    action("Paste", HotkeyGlyph.chevronLeft, Self.enter)
                }
            }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(IslandInk.color.opacity(0.76))
        .lineLimit(1)
        .allowsHitTesting(false)
    }

    private func action(_ title: String, _ key: KeycapContent, _ other: KeycapContent? = nil) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                cap(key)
                if let other {
                    if other == Self.enter {
                        Text("or").foregroundStyle(IslandInk.color.opacity(0.58)).padding(.horizontal, 1)
                    }
                    cap(other)
                }
            }
            Text(title)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(key.spokenName)" + (other.map { " or \($0.spokenName)" } ?? ""))
    }

    static func scale(pressed: Bool, reduceMotion: Bool) -> CGFloat {
        pressed && !reduceMotion ? 0.76 : 0.84
    }

    private func cap(_ key: KeycapContent) -> some View {
        let active = pressed == key
        var hint = HotkeyHintView(contents: [key], style: .keycaps, size: .compact)
        hint.highlightedCaps = active ? [key] : []
        hint.highlightColor = Color(white: 0.9)
        return hint
            .environment(\.colorScheme, active ? .light : .dark)
            .scaleEffect(Self.scale(pressed: active, reduceMotion: reduceMotion))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: active)
            .frame(width: 14, height: 14)
    }
}
