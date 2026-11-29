import Foundation

/// One physical key press: the virtual keycode and whether Shift was held.
public struct LayoutKeyPress: Hashable, Sendable {
    public let key: UInt16
    public let shift: Bool

    public init(key: UInt16, shift: Bool) {
        self.key = key
        self.shift = shift
    }

    public static let spaceKey: UInt16 = 49
}

/// What a layout prints for each key press, dead keys included. Built from the
/// tables `dump_layouts.swift` reads out of macOS, so the core never guesses a
/// layout: Russian and Russian-PC differ on punctuation keys.
public struct KeyboardLayout: Sendable {
    private struct DeadPair: Hashable { let dead: LayoutKeyPress; let next: LayoutKeyPress }

    public let name: String
    private let table: [LayoutKeyPress: String]
    private let dead: Set<LayoutKeyPress>
    private let compose: [DeadPair: String]

    public init(name: String, json: [String: Any]) {
        self.name = name
        var table: [LayoutKeyPress: String] = [:]
        for (key, row) in json["keys"] as? [String: [String: String]] ?? [:] {
            guard let code = UInt16(key) else { continue }
            table[LayoutKeyPress(key: code, shift: false)] = row["plain"] ?? ""
            table[LayoutKeyPress(key: code, shift: true)] = row["shift"] ?? ""
        }
        var dead: Set<LayoutKeyPress> = []
        var compose: [DeadPair: String] = [:]
        for (char, presses) in json["dead"] as? [String: [[String]]] ?? [:] where presses.count == 2 {
            let pair = presses.compactMap { p -> LayoutKeyPress? in
                guard p.count == 2, let code = UInt16(p[0]) else { return nil }
                return LayoutKeyPress(key: code, shift: p[1] == "shift")
            }
            guard pair.count == 2 else { continue }
            dead.insert(pair[0])
            compose[DeadPair(dead: pair[0], next: pair[1])] = char
        }
        self.table = table
        self.dead = dead
        self.compose = compose
    }

    /// A layout read live from macOS: what each press prints, and the
    /// characters typed as a dead key followed by another key.
    public init(name: String, table: [LayoutKeyPress: String],
                compositions: [(dead: LayoutKeyPress, next: LayoutKeyPress, character: String)]) {
        self.name = name
        self.table = table
        self.dead = Set(compositions.map(\.dead))
        var compose: [DeadPair: String] = [:]
        for item in compositions { compose[DeadPair(dead: item.dead, next: item.next)] = item.character }
        self.compose = compose
    }

    /// The presses that type `text` in this layout, one per character; nil
    /// when a character is not on a single key of it.
    public func presses(typing text: String) -> [LayoutKeyPress]? {
        var result: [LayoutKeyPress] = []
        for character in text {
            let wanted = String(character)
            guard let press = table.filter({ $0.value == wanted })
                .map(\.key).min(by: { ($0.shift ? 1 : 0, $0.key) < ($1.shift ? 1 : 0, $1.key) }) else { return nil }
            result.append(press)
        }
        return result
    }

    /// Whether the layout prints anything for this press. Keys outside the
    /// table (arrows, the keypad) are not text the core can follow.
    public func prints(_ press: LayoutKeyPress) -> Bool {
        dead.contains(press) || !(table[press] ?? "").isEmpty
    }

    public static func loadAll(from url: URL) throws -> [String: KeyboardLayout] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        var result: [String: KeyboardLayout] = [:]
        for (name, value) in object as? [String: [String: Any]] ?? [:] {
            result[name] = KeyboardLayout(name: name, json: value)
        }
        return result
    }

    /// The text the presses put on screen, composing dead keys the way macOS does.
    public func render(_ presses: some Sequence<LayoutKeyPress>) -> String {
        var out = ""
        var pending: LayoutKeyPress?
        for press in presses {
            if let waiting = pending {
                pending = nil
                if let composed = compose[DeadPair(dead: waiting, next: press)] {
                    out += composed
                    continue
                }
                out += table[waiting] ?? ""
            }
            if dead.contains(press) {
                pending = press
            } else {
                out += table[press] ?? ""
            }
        }
        if let waiting = pending { out += table[waiting] ?? "" }
        return out
    }
}
