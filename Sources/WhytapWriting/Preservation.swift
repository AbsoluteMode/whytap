import Foundation

extension Lexicon {
    /// Exclusions are asymmetric. They must never become spelling proposals
    /// or artificially increase a word's likelihood in the other layout.
    func preserve(_ raw: String, against proposed: String) -> Bool {
        let w = raw.lowercased()
        let z = proposed.lowercased()
        guard w != z, !w.isEmpty, let l = script(w),
            config.slips[w] == nil
        else { return false }
        if l == .en && (w == "n't" || w == "n’t") { return true }
        if config.contractions[w]?.contains(z) == true { return false }
        if raw.upperCaseOnly && raw.count > 1 { return true }
        // UI identifiers such as appbars are ordinary compounds in source notes.
        if l == .en
            && ["app", "nav", "tool", "side", "tab", "scroll"].contains(where: {
                w == $0 + "bar" || w == $0 + "bars"
            })
        {
            return true
        }
        if let record = recognition[w] {
            if record == "title" {
                if raw.first?.isUppercase == true { return true }
                if (l == .ru || w.count > 3) && w.sorted() != z.sorted() { return true }
            }
            // Real comments include misspellings. Mere occurrence is not
            // enough to veto a missing letter, a swap or repeated keys.
            if record == "rare", (4...7).contains(w.count), w.count == z.count,
                w.sorted() != z.sorted(), !w.contains("ь"), !z.contains("ъ")
            {
                return true
            }
            if record == "common", l == .ru && w.count <= 3 && Set(w).count > 1,
                w.count == z.count || raw.first?.isUppercase == true
            {
                return true
            }
        }
        if l == .ru && w.count <= 3 && russianShort.contains(w) {
            // Swaps keep the same characters. An omission can be confirmed
            // by context. A substitution in a short valid word is ambiguous.
            if w.count == z.count && w.sorted() != z.sorted() { return true }
            if w.count == 2 && Set(w).count > 1 && recognition[w] != nil { return true }
        }
        if z.contains(" ") && (knownForm(w) || (l == .ru && w.count > 8 && w.hasPrefix("не"))) {
            let a = z.components(separatedBy: " ")
            if a.count == 2 && pairs.lookup(z) == 0 && pairs.lookup(z, 1) == 0 { return true }
        }
        return false
    }
}
