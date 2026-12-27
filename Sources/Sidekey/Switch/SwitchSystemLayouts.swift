import Carbon
import Foundation

/// One keyboard layout enabled in macOS, with what each key prints.
struct SwitchInputSource {
    let id: String
    /// "en", "ru": the first language macOS lists for the layout.
    let language: String
    let layout: KeyboardLayout
    fileprivate let source: TISInputSource
}

/// The only place Switch talks to macOS about keyboard layouts. Text Input
/// Sources calls are main-thread only. Tables come from `UCKeyTranslate`, so
/// Russian and Russian-PC keep their different punctuation keys.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
enum SwitchSystemLayouts {
    /// The printable block of an ANSI keyboard, Space included.
    static let keyCodes: [UInt16] = Array(0...50).filter { $0 != 36 && $0 != 48 }

    /// Languages Switch has a frequency table for, besides English. The
    /// pair is always English and one of these. Hindi and Thai have research
    /// tables but are not offered: Thai has no spaces between words and Switch
    /// decides at a space; a Hindi syllable is built from several keys.
    nonisolated static let languages = ["ru", "uk", "be", "kk", "bg", "sr", "mk", "el", "he", "ar", "fa", "hy", "ka"]

    /// The same list in words, for the screens that name it.
    nonisolated static let languageNames = "Russian, Ukrainian, Belarusian, Kazakh, Bulgarian, Serbian, Macedonian, "
        + "Greek, Hebrew, Arabic, Persian, Armenian or Georgian"

    /// The English layout and the layout of `language` (or of the first
    /// supported language the person has enabled), in that order; nil unless
    /// both are there.
    static func pair(language: String? = nil, in sources: [SwitchInputSource]? = nil) -> [SwitchInputSource]? {
        let sources = sources ?? enabled()
        guard let english = sources.first(where: { $0.language == "en" }) else { return nil }
        let native = language.flatMap { wanted in sources.first { $0.language == wanted && offers($0) } }
            ?? sources.first(where: offers)
        guard let native, languages.contains(native.language) else { return nil }
        return [english, native]
    }

    /// A layout of a supported language that prints that language's own
    /// script. Serbian has a Latin layout too: there is nothing to switch
    /// between it and the English one.
    static func offers(_ source: SwitchInputSource) -> Bool {
        guard languages.contains(source.language) else { return false }
        // The keys of A, S and D.
        let sample = source.layout.render([0, 1, 2].map { LayoutKeyPress(key: $0, shift: false) })
        return !sample.isEmpty && !sample.unicodeScalars.allSatisfy(\.isASCII)
    }

    /// The supported languages among the enabled layouts, in macOS's order.
    static func available(in sources: [SwitchInputSource]? = nil) -> [String] {
        var seen: [String] = []
        for source in sources ?? enabled() where offers(source) && !seen.contains(source.language) {
            seen.append(source.language)
        }
        return seen
    }

    static func enabled() -> [SwitchInputSource] {
        let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String,
                      kTISPropertyInputSourceIsSelectCapable as String: true] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }
        return list.compactMap(describe)
    }

    static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return identifier(of: source)
    }

    @discardableResult
    static func select(_ source: SwitchInputSource) -> Bool {
        TISSelectInputSource(source.source) == noErr
    }

    private static func identifier(of source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func describe(_ source: TISInputSource) -> SwitchInputSource? {
        guard let id = identifier(of: source),
              let languagesPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
              let language = (Unmanaged<CFArray>.fromOpaque(languagesPointer).takeUnretainedValue() as? [String])?.first,
              let dataPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(dataPointer).takeUnretainedValue() as Data
        let layout: KeyboardLayout? = data.withUnsafeBytes { raw in
            guard let pointer = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return table(name: id, layout: pointer)
        }
        guard let layout else { return nil }
        return SwitchInputSource(id: id, language: String(language.prefix(2)), layout: layout, source: source)
    }

    private static let states: [(shift: Bool, modifiers: UInt32)] = [(false, 0), (true, UInt32(shiftKey >> 8))]

    private static func table(name: String, layout: UnsafePointer<UCKeyboardLayout>) -> KeyboardLayout {
        var table: [LayoutKeyPress: String] = [:]
        var compositions: [(dead: LayoutKeyPress, next: LayoutKeyPress, character: String)] = []
        for key in keyCodes {
            for state in states {
                let press = LayoutKeyPress(key: key, shift: state.shift)
                var ignored: UInt32 = 0
                table[press] = translate(layout, key, state.modifiers, noDeadKeys: true, dead: &ignored)
                // A dead key prints nothing and leaves a state for the next key.
                var dead: UInt32 = 0
                guard translate(layout, key, state.modifiers, noDeadKeys: false, dead: &dead).isEmpty, dead != 0 else {
                    continue
                }
                for next in keyCodes {
                    for nextState in states {
                        var carried = dead
                        let composed = translate(layout, next, nextState.modifiers, noDeadKeys: false, dead: &carried)
                        var plainIgnored: UInt32 = 0
                        let plain = translate(layout, next, nextState.modifiers, noDeadKeys: true, dead: &plainIgnored)
                        if composed.count == 1, composed != plain {
                            compositions.append((press, LayoutKeyPress(key: next, shift: nextState.shift), composed))
                        }
                    }
                }
            }
        }
        return KeyboardLayout(name: name, table: table, compositions: compositions)
    }

    private static func translate(_ layout: UnsafePointer<UCKeyboardLayout>, _ key: UInt16, _ modifiers: UInt32,
                                  noDeadKeys: Bool, dead: inout UInt32) -> String {
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let options = noDeadKeys ? OptionBits(1 << kUCKeyTranslateNoDeadKeysBit) : 0
        let status = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                    options, &dead, 4, &length, &characters)
        return status == noErr ? String(utf16CodeUnits: characters, count: length) : ""
    }
}
