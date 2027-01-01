import CoreGraphics
import Foundation

/// Dia and the ChatGPT desktop composer can acknowledge AXSelectedText without
/// inserting it. Send text to that process only, never a global shortcut.
// WHY: docs/decisions/2026-12-16-drop-remote-clipboard.md
enum DropUnicodeInput {
    static let eventLimit = 32

    /// A remote clipboard rules out Cmd+V. A replacement must fit in one
    /// event to avoid deleting a selection and posting only half its text.
    /// Trim whole graphemes, comparing actual UTF-16 rather than canonical
    /// equivalence. The caller still verifies the entire draft.
    static func correction(from original: String, to updated: String) -> (range: NSRange, text: String)? {
        var old = original[...]
        var new = updated[...]
        while let a = old.first, let b = new.first, a.utf16.elementsEqual(b.utf16) {
            old.removeFirst()
            new.removeFirst()
        }
        while let a = old.last, let b = new.last, a.utf16.elementsEqual(b.utf16) {
            old.removeLast()
            new.removeLast()
        }
        guard !old.isEmpty || !new.isEmpty else { return nil }
        // A pure insertion or deletion needs a real selection and a
        // nonempty payload. Include a verified left neighbour if needed.
        while old.isEmpty || new.isEmpty || new.first?.isNewline == true {
            guard old.startIndex > original.startIndex, new.startIndex > updated.startIndex else { return nil }
            old = original[original.index(before: old.startIndex)..<old.endIndex]
            new = updated[updated.index(before: new.startIndex)..<new.endIndex]
        }
        guard new.utf16.count <= eventLimit else { return nil }
        return (NSRange(old.startIndex..<old.endIndex, in: original), String(new))
    }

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
            guard count <= eventLimit else { return nil }
            if units + count > eventLimit {
                if character.isNewline {
                    guard let end = chunk.lastIndex(where: { !$0.isNewline }),
                          end != chunk.startIndex else { return nil }
                    result.append(String(chunk[..<end]))
                    chunk = String(chunk[end...])
                    units = chunk.utf16.count
                    guard units + count <= eventLimit else { return nil }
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
