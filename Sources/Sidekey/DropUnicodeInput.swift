import CoreGraphics
import Foundation

/// Dia and the ChatGPT desktop composer can acknowledge AXSelectedText without
/// inserting it. Send text to that process only, never a global shortcut.
// WHY: docs/decisions/2026-12-16-drop-remote-clipboard.md
enum DropUnicodeInput {
    /// Build the complete sequence before posting. Keep graphemes intact
    /// and keep line breaks with preceding text. Electron can discard an
    /// event starting with a line break. Never synthesize Return.
    static func chunks(_ text: String) -> [String]? {
        guard !text.isEmpty, text.first?.isNewline == false else { return nil }
        var result: [String] = []
        var chunk = ""
        var units = 0
        for character in text {
            let count = character.utf16.count
            guard count <= 32 else { return nil }
            if units + count > 32 {
                if character.isNewline {
                    guard let end = chunk.lastIndex(where: { !$0.isNewline }),
                          end != chunk.startIndex else { return nil }
                    result.append(String(chunk[..<end]))
                    chunk = String(chunk[end...])
                    units = chunk.utf16.count
                    guard units + count <= 32 else { return nil }
                } else {
                    result.append(chunk)
                    chunk = ""
                    units = 0
                }
            }
            chunk.append(character)
            units += count
        }
        result.append(chunk)
        return result
    }

    static func post(_ text: String, to pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
            event.postToPid(pid)
        }
        return true
    }
}
