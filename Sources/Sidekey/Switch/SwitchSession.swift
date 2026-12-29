import Foundation

/// The text change Switch asks the key tap to type: remove `deleteCount`
/// characters before the cursor, type `text`, make `layout` (0 English, 1 the
/// other language) the active one.
struct SwitchEdit: Equatable {
    /// Only this exact suffix can be changed inside a Whytap editor.
    let original: String
    var deleteCount: Int { original.unicodeScalars.count }
    let text: String
    let layout: Int
    /// Backspace takes this change back for a few seconds.
    let undoable: Bool

    /// The full original is still needed for local validation and undo.
    /// External editors need only the changed suffix, so adding a comma
    /// never deletes and retypes the word before it.
    var changedSuffix: SwitchEdit {
        let common = zip(original, text).prefix { $0.utf8.elementsEqual($1.utf8) }.count
        guard common > 0 else { return self }
        return SwitchEdit(original: String(original.dropFirst(common)), text: String(text.dropFirst(common)),
                          layout: layout, undoable: undoable)
    }
}

/// A replacement the person keeps taking back: what they typed and what
/// Switch turned it into.
struct SwitchSuggestion: Hashable {
    let typed: String
    let converted: String
}

/// The keys that turn the last word by hand. Option-Z by default: the
/// owner found Option-Shift-Space too awkward, and Option-Z only types a
/// symbol nobody needs.
struct SwitchShortcut: Equatable, Codable {
    var keyCode: UInt16
    var shift = false
    var command = false
    var control = false
    var option = false

    static let standard = SwitchShortcut(keyCode: 6, option: true)

    /// A bare key or Shift alone would take a letter away from typing.
    var isUsable: Bool { command || control || option }

    func matches(keyCode: UInt16, _ modifiers: SwitchSession.Modifiers) -> Bool {
        keyCode == self.keyCode && modifiers.shift == shift && modifiers.command == command
            && modifiers.control == control && modifiers.option == option
    }

    /// Keycaps in the order macOS writes them; `key` is the key's own label.
    func keycaps(key: String) -> [String] {
        (control ? ["\u{2303}"] : []) + (option ? ["\u{2325}"] : []) + (shift ? ["\u{21E7}"] : [])
            + (command ? ["\u{2318}"] : []) + [key]
    }
}

/// What the key tap does with one press.
struct SwitchKeyOutcome: Equatable {
    enum Action: Equatable {
        case correction(TypeHelperOptions)
        case undoEarlier
        case undo
    }

    /// The press does not reach the app (it was Switch's own command, or the
    /// space that the typed `edit` already ends with).
    var swallow = false
    var edit: SwitchEdit?
    var keepsLayout = false
    var action: Action?
    /// The same replacement was taken back twice: worth offering an exception.
    var suggestion: SwitchSuggestion?
    /// The person answered the exception question with its keys.
    var answer: Bool?
    /// Backspace no longer takes the last change back: the island stops
    /// showing that it does.
    var undoEnded = false

    static let pass = SwitchKeyOutcome()
}

/// Turns raw key presses into decisions: feeds the core, keeps the
/// Backspace-undo window and the hand-flip command. No AppKit and no taps, so
/// the whole interaction is tested as plain values. Not thread-safe: the tap
/// owns it under a lock. It remembers only the last few words in memory.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
final class SwitchSession {
    struct Modifiers: Equatable {
        var shift = false
        var capsLock = false
        var command = false
        var control = false
        var option = false
        var function = false
        var repeated = false
    }

    static let backspaceKey: UInt16 = 51
    static let spaceKey: UInt16 = 49
    static let returnKey: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    /// How long after a replacement Backspace still means "take it back".
    /// Longer than that it is ordinary deleting.
    // WHY: docs/decisions/2026-12-29-switch-mixed-lines.md
    static let undoWindow: TimeInterval = 4
    static let undosBeforeAsking = 2
    /// Option-Y and Option-N answer the exception question while it is shown.
    static let yesKey: UInt16 = 16
    static let noKey: UInt16 = 45

    private let switcher: LayoutSwitcher
    /// Only one source can feed a word. When Whytap owns the keyboard the
    /// global tap must not inspect or retype its keys.
    enum Destination {
        case external, local, paused
        /// The app in front is one Switch stays out of. A panel over it
        /// (Raycast over a terminal) can still take words.
        case quiet
    }
    var destination: Destination = .external {
        didSet {
            panel = nil
            forget()
        }
    }
    /// The panel that has the keyboard over the app in front, if any.
    private(set) var panel: SwitchPanel?

    /// The global tap may read and retype keys now.
    var followsKeys: Bool {
        guard let panel else { return destination == .external }
        return !panel.quiet && (destination == .external || destination == .quiet)
    }

    /// The keys go to another window than before: the words typed so far
    /// are not before its cursor.
    func keyboardMoved(to reading: SwitchKeyboardOwner.Reading) {
        guard !reading.allowsEdit(in: panel) else { return }
        if case .panel(let next) = reading { panel = next } else { panel = nil }
        count("panel")
        forget()
    }
    /// Focus can change while a global edit waits for the main thread.
    private(set) var focusRevision = 0
    /// False while macOS uses a layout outside the pair.
    private var layoutInPair = true
    private let hasSecondLayout: Bool
    var flipShortcut = SwitchShortcut.standard
    /// The exception question is on screen: its two keys are taken.
    var asking = false
    /// The boundary key belongs to the user. Undo keeps it, whether it
    /// was the space ending a word or the mark that removed that space.
    private struct Change {
        let replacement: LayoutReplacement
        let time: TimeInterval
        var boundary = " "
    }
    private var lastChange: Change?
    private var undoCounts: [String: Int] = [:]
    /// How many presses ended where, by step name. Counts only: no key and
    /// no text is kept. Shown on the Switch screen while it is being tried.
    private(set) var counts: [String: Int] = [:]

    private func count(_ step: String) {
        counts[step, default: 0] += 1
        // Every step but a plain key is also a line of the trace.
        if step != "keys", step != "spaces", step != "retyped" { note(step) }
    }

    /// The last steps and decisions, newest last: rule names and numbers, no text.
    private(set) var trace: [String] = []

    private func note(_ line: String) {
        trace.append(line)
        if trace.count > 40 { trace.removeFirst(trace.count - 40) }
    }

    init(switcher: LayoutSwitcher, hasSecondLayout: Bool = true) {
        self.hasSecondLayout = hasSecondLayout
        if !hasSecondLayout { switcher.automaticLayout = false }
        self.switcher = switcher
        switcher.trace = { [weak self] in self?.note($0) }
    }

    var activeLayout: Int { switcher.active }

    var automaticLayout: Bool {
        get { switcher.automaticLayout }
        set { switcher.automaticLayout = hasSecondLayout && newValue }
    }

    var writing: LayoutWriting? {
        get { switcher.writing }
        set { switcher.writing = newValue }
    }

    var forced: Set<String> {
        get { switcher.forced }
        set { switcher.forced = newValue }
    }

    /// The layout macOS has now, read on the main thread a few times a second
    /// as well as on its notification: the only source of truth.
    func syncSystemLayout(_ index: Int?) {
        guard let index else {
            if layoutInPair { systemLayoutChanged(to: nil) }
            return
        }
        guard !layoutInPair || index != switcher.active else {
            preserveTypedPrefixOnLayoutChange()
            return
        }
        count("polled")
        systemLayoutChanged(to: index)
    }

    /// The exception question about `typed` left the screen: a No is final
    /// for this run, silence is "not seen" and is asked again, twice at most.
    func questionEnded(typed: String, declined: Bool) {
        let key = typed.lowercased()
        if declined { self.declined.insert(key) } else { unanswered[key, default: 0] += 1 }
    }

    static let questionsWithoutAnswer = 2
    private var declined: Set<String> = []
    private var unanswered: [String: Int] = [:]

    var exceptions: Set<String> {
        get { switcher.exceptions }
        set { switcher.exceptions = newValue }
    }

    /// A click, another app in front, focus elsewhere: the text before the
    /// cursor is no longer what was typed.
    func forget() {
        focusRevision &+= 1
        count("forgot")
        switcher.reset()
        // A word taken back stays as typed only where it was taken back: the
        // next time it is retyped elsewhere, a second undo offers an exception.
        switcher.forgetUndone()
        lastChange = nil
        justArrived = true
    }

    /// Why a decided edit was not typed. Counted by name only, so a window
    /// where corrections never arrive can be told from one with no mistakes.
    enum Rejection: String, CaseIterable {
        /// The keys go to another window than the word did.
        case moved
        /// The field shows other text before the cursor, or a selection.
        case changed
        /// The field cannot be read and the edit needs that.
        case unreadable
        /// Return in a panel: it may run the result found for the old text.
        case panelReturn
        /// Focus, a password field or the event itself ruled it out.
        case focus

        var step: String { "rejected \(rawValue)" }
    }

    /// The decision advanced the core but the field no longer matches.
    /// No layout or undo should survive a change we never delivered.
    func rejectedEdit(restoring layout: Int, because reason: Rejection = .focus) {
        count(reason.step)
        // It may be the panel that is gone. The next key asks again.
        panel = nil
        forget()
        if switcher.active != layout { switcher.layoutChanged(to: layout) }
    }

    /// macOS reports the layout now in use: an index of the pair, or nil for
    /// any other layout. A change Switch made itself arrives here too and
    /// matches what the core already has.
    func systemLayoutChanged(to index: Int?) {
        note("macos layout \(index.map(String.init) ?? "other") core \(switcher.active)")
        guard let index else {
            layoutInPair = false
            forget()
            return
        }
        layoutInPair = true
        guard index != switcher.active else { return }
        // No word finished since the person arrived here (another app, a
        // click): the notice is macOS's late word about the layout it chose
        // with the app, and the keys typed meanwhile belong to the word.
        // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
        switcher.layoutChanged(to: index, keepingWord: justArrived)
        justArrived = false
        lastChange = nil
    }

    /// The first word may still belong to a late layout notice after focus.
    private var justArrived = true

    /// The keys already in the field predate a possible manual switch.
    /// Keep following the word as usual unless macOS actually switches.
    func preserveTypedPrefixOnLayoutChange() {
        if switcher.hasCurrentWord { justArrived = false }
    }

    /// `printed` is the character the key event carries; it is compared with
    /// the core's layout for diagnostics only.
    func keyDown(keyCode: UInt16, modifiers: Modifiers, printed: String? = nil, now: TimeInterval,
                 local: Bool = false) -> SwitchKeyOutcome {
        guard local ? destination == .local : followsKeys else { return .pass }
        let couldTakeBack = canTakeBack
        var outcome = handle(keyCode: keyCode, modifiers: modifiers, printed: printed, now: now)
        if couldTakeBack, !canTakeBack, outcome.edit == nil { outcome.undoEnded = true }
        return outcome
    }

    /// A replacement is waiting that Backspace would take back.
    var canTakeBack: Bool { lastChange != nil }

    private func handle(keyCode: UInt16, modifiers: Modifiers, printed: String?, now: TimeInterval) -> SwitchKeyOutcome {
        count("keys")
        if asking, modifiers.option, !modifiers.command, !modifiers.control, !modifiers.shift,
           keyCode == Self.yesKey || keyCode == Self.noKey {
            return SwitchKeyOutcome(swallow: true, answer: keyCode == Self.yesKey)
        }
        // The character in the event is only counted, never trusted: in the
        // owner's trial it sometimes came from the layout before the switch
        // and sent the core to the wrong one.
        if let printed, !printed.isEmpty, !modifiers.command, !modifiers.control, !modifiers.option,
           !modifiers.capsLock {
            let press = LayoutKeyPress(key: keyCode, shift: modifiers.shift)
            if printed != switcher.layouts[switcher.active].render([press]),
               printed == switcher.layouts[1 - switcher.active].render([press]) {
                count("eventDisagrees")
            }
        }
        guard layoutInPair else { count("otherLayout"); return .pass }
        // The hand-flip shortcut turns the last word Switch left alone.
        // Taking a change back is Backspace's job only (the owner's choice).
        if hasSecondLayout, flipShortcut.matches(keyCode: keyCode, modifiers) {
            lastChange = nil
            guard let flipped = switcher.flipLast() else { return SwitchKeyOutcome(swallow: true) }
            return SwitchKeyOutcome(swallow: true, edit: SwitchEdit(
                original: flipped.original, text: flipped.insert, layout: flipped.layout, undoable: false),
                action: .correction(.layout))
        }
        // A shortcut of the app in front, or an Option character the tables do not cover.
        if modifiers.command || modifiers.control || modifiers.option {
            count("shortcut")
            forget()
            return .pass
        }
        if keyCode == Self.backspaceKey {
            if let undo = takeBack(now: now, window: Self.undoWindow) { note("UNDO backspace"); return undo }
            note("bs")
            lastChange = nil
            switcher.backspace()
            return .pass
        }
        if keyCode == Self.returnKey || keyCode == Self.keypadEnter {
            // The physical Return stays in the original event stream.
            // Undo must never reach back into a message already submitted.
            defer { forget() }
            guard modifiers == Modifiers(), let final = switcher.finishForReturn() else { return .pass }
            count("retyped")
            return SwitchKeyOutcome(edit: SwitchEdit(original: final.original, text: final.insert,
                                                      layout: final.layout, undoable: false),
                                    keepsLayout: final.staysInLayout, action: .correction(final.corrections))
        }
        let press = LayoutKeyPress(key: keyCode, shift: modifiers.shift)
        // Caps Lock, Tab, arrows, the keypad: not text the core follows.
        guard !modifiers.capsLock, switcher.layouts[switcher.active].prints(press) else {
            count(modifiers.capsLock ? "capsLock" : "notText")
            forget()
            return .pass
        }
        lastChange = nil
        let change: Change
        if let (word, mark) = switcher.attachPunctuation(press) {
            let removeSpace = LayoutReplacement(deleteCount: word.unicodeScalars.count + 1, insert: word,
                                                layout: activeLayout, original: word + " ", staysInLayout: true,
                                                corrections: .punctuation)
            change = Change(replacement: removeSpace, time: now, boundary: mark)
        } else {
            if switcher.isSeparator(press) { count("spaces"); justArrived = false }
            guard let replacement = switcher.feed(press) else { return .pass }
            change = Change(replacement: replacement, time: now)
        }
        count("retyped")
        lastChange = change
        let replacement = change.replacement
        return SwitchKeyOutcome(swallow: true, edit: SwitchEdit(
            original: replacement.original, text: replacement.insert + change.boundary, layout: replacement.layout,
            undoable: true), keepsLayout: replacement.staysInLayout, action: .correction(replacement.corrections))
    }

    /// One letter taken back says nothing about the next time: the same key
    /// is a word in one phrase and a label in another, so it is neither
    /// counted towards the exception question nor kept from being turned.
    static func remembers(_ original: String) -> Bool {
        original.split(separator: " ").contains { $0.unicodeScalars.filter(\.properties.isAlphabetic).count > 1 }
    }

    private func takeBack(now: TimeInterval, window: TimeInterval) -> SwitchKeyOutcome? {
        guard let change = lastChange, now - change.time <= window else { return nil }
        // The last word was replaced on its own evidence and took earlier
        // words along ("gj yfghbvth" -> "по например"): the first undo returns
        // only those, the next one the rest.
        let whole = change.replacement
        if let last = whole.anchorOriginal, let kept = whole.anchorInsert, whole.original.hasSuffix(" " + last) {
            let dragged = String(whole.original.dropLast(last.count + 1))
            let mixed = dragged + " " + kept
            let separator = whole.corrections.contains(.punctuation) && whole.insert.hasSuffix(", " + kept) ? 2 : 1
            switcher.didUndoDragged(dragged)
            lastChange = Change(replacement: LayoutReplacement(deleteCount: 0, insert: mixed, layout: whole.layout,
                                                               original: whole.original), time: now)
            let key = dragged.lowercased()
            if Self.remembers(dragged) { undoCounts[key, default: 0] += 1 }
            note("UNDO dragged")
            return SwitchKeyOutcome(
                swallow: true,
                edit: SwitchEdit(original: whole.insert + " ", text: mixed + " ", layout: whole.layout, undoable: true),
                action: .undoEarlier,
                suggestion: undoCounts[key, default: 0] >= Self.undosBeforeAsking && !declined.contains(key)
                    && unanswered[key, default: 0] < Self.questionsWithoutAnswer
                    ? SwitchSuggestion(typed: dragged, converted: String(whole.insert.dropLast(kept.count + separator))) : nil)
        }
        lastChange = nil
        if change.boundary == " " { switcher.didUndo(whole) } else { switcher.reset() }
        let key = change.replacement.original.lowercased()
        // A comma is a decision about a phrase. Adding both words to
        // Never replace would disable unrelated layout corrections.
        let phrase = whole.staysInLayout && whole.original.contains(" ")
        if !phrase && Self.remembers(whole.original) { undoCounts[key, default: 0] += 1 }
        return SwitchKeyOutcome(
            swallow: true,
            edit: SwitchEdit(original: change.replacement.insert + change.boundary,
                             text: change.replacement.original + change.boundary,
                             layout: change.replacement.previousLayout, undoable: false),
            keepsLayout: whole.staysInLayout,
            action: .undo,
            suggestion: !phrase && undoCounts[key, default: 0] >= Self.undosBeforeAsking && !declined.contains(key)
                && unanswered[key, default: 0] < Self.questionsWithoutAnswer
                ? SwitchSuggestion(typed: change.replacement.original, converted: change.replacement.insert) : nil)
    }
}
