// Phase 1: dump the keyboard layouts installed in macOS as JSON.
// For every layout: virtual keycode -> [plain, shift, capsLock, option] characters,
// translated with UCKeyTranslate without touching the active input source, plus
// "dead": composed character -> the two key presses (dead key, then letter) that type it.
// Run: swift dump_layouts.swift > data/layouts.json
import Carbon
import Foundation

let wanted: [String: String] = [
    "com.apple.keylayout.US": "en-US",
    "com.apple.keylayout.ABC": "en-ABC",
    "com.apple.keylayout.British": "en-GB",
    "com.apple.keylayout.Russian": "ru-Apple",
    "com.apple.keylayout.RussianWin": "ru-PC",
    "com.apple.keylayout.Russian-Phonetic": "ru-Phonetic",
    "com.apple.keylayout.Ukrainian": "uk-Legacy",
    "com.apple.keylayout.Ukrainian-PC": "uk-PC",
    "com.apple.keylayout.Bulgarian": "bg-Standard",
    "com.apple.keylayout.Bulgarian-Phonetic": "bg-Phonetic",
    "com.apple.keylayout.Greek": "el",
    "com.apple.keylayout.Hebrew": "he",
    "com.apple.keylayout.Hebrew-QWERTY": "he-QWERTY",
    "com.apple.keylayout.Arabic": "ar",
    "com.apple.keylayout.ArabicPC": "ar-PC",
    "com.apple.keylayout.Spanish-ISO": "es-ISO",
    "com.apple.keylayout.Spanish": "es-Legacy",
    "com.apple.keylayout.Byelorussian": "be",
    "com.apple.keylayout.Kazakh": "kk",
    "com.apple.keylayout.Serbian": "sr",
    "com.apple.keylayout.Macedonian": "mk",
    "com.apple.keylayout.Georgian-QWERTY": "ka-QWERTY",
    "com.apple.keylayout.Armenian-HMQWERTY": "hy-HMQWERTY",
    "com.apple.keylayout.Armenian-WesternQWERTY": "hy-Western",
    "com.apple.keylayout.Persian": "fa",
    "com.apple.keylayout.Persian-ISIRI2901": "fa-ISIRI",
    "com.apple.keylayout.Thai": "th",
    "com.apple.keylayout.Devanagari": "hi",
    "com.apple.keylayout.Devanagari-QWERTY": "hi-QWERTY",
]

// ANSI keycodes of the printable block (letters, digits, punctuation, space).
let keycodes: [UInt16] = Array(0...50).filter { ![36, 48, 49].contains($0) } + [49]
// Carbon modifier bits shifted right by 8, as UCKeyTranslate expects.
let states: [(String, UInt32)] = [
    ("plain", 0), ("shift", UInt32(shiftKey >> 8)),
    ("caps", UInt32(alphaLock >> 8)), ("option", UInt32(optionKey >> 8)),
]

func translate(_ layout: UnsafePointer<UCKeyboardLayout>, _ key: UInt16, _ mods: UInt32) -> String {
    var dead: UInt32 = 0
    var length = 0
    var chars = [UniChar](repeating: 0, count: 4)
    let status = UCKeyTranslate(
        layout, key, UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
        OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
    return status == noErr ? String(utf16CodeUnits: chars, count: length) : ""
}

/// Characters typed as a dead key followed by a letter (Greek ά, Spanish á).
func deadCompositions(_ layout: UnsafePointer<UCKeyboardLayout>) -> [String: [[String]]] {
    var result: [String: [[String]]] = [:]
    let pair = states.prefix(2)
    for deadKey in keycodes {
        for (deadLabel, deadMods) in pair {
            var state: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            UCKeyTranslate(layout, deadKey, UInt16(kUCKeyActionDown), deadMods, UInt32(LMGetKbdType()),
                           0, &state, 4, &length, &chars)
            guard length == 0, state != 0 else { continue }
            for key in keycodes {
                for (label, mods) in pair {
                    var next = state
                    var n = 0
                    var composed = [UniChar](repeating: 0, count: 4)
                    UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), mods, UInt32(LMGetKbdType()),
                                   0, &next, 4, &n, &composed)
                    guard n == 1 else { continue }
                    let text = String(utf16CodeUnits: composed, count: n)
                    if text != translate(layout, key, mods), result[text] == nil {
                        result[text] = [[String(deadKey), deadLabel], [String(key), label]]
                    }
                }
            }
        }
    }
    return result
}

let filter = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary
let sources = TISCreateInputSourceList(filter, true).takeRetainedValue() as! [TISInputSource]
var out: [String: Any] = [:]
var all: [String] = []
for source in sources {
    guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
    let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
    all.append(id)
    guard let name = wanted[id],
          let dataPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
    let data = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue() as Data
    var keys: [String: [String: String]] = [:]
    var dead: [String: [[String]]] = [:]
    data.withUnsafeBytes { raw in
        let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!
        for key in keycodes {
            var row: [String: String] = [:]
            for (label, mods) in states { row[label] = translate(layout, key, mods) }
            keys[String(key)] = row
        }
        dead = deadCompositions(layout)
    }
    out[name] = ["id": id, "keys": keys, "dead": dead]
}
let missing = wanted.filter { out[$0.value] == nil }.map(\.key).sorted()
FileHandle.standardError.write("layouts: \(out.count), missing: \(missing), installed total: \(all.count)\n".data(using: .utf8)!)
let json = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(json)
