import AppKit
import Carbon
import Combine
import Foundation

extension SwitchShortcut {
    init?(shortcut: HotkeyShortcut) {
        guard let combo = shortcut.combo, let code = UInt16(exactly: combo.keyCode) else { return nil }
        let flags = combo.cgEventFlags
        self.init(keyCode: code, shift: flags.contains(.maskShift), command: flags.contains(.maskCommand),
                  control: flags.contains(.maskControl), option: flags.contains(.maskAlternate))
    }

    var combo: HotkeyTapCombo {
        var modifiers: UInt32 = 0
        if option { modifiers |= UInt32(optionKey) }
        if command { modifiers |= UInt32(cmdKey) }
        if control { modifiers |= UInt32(controlKey) }
        if shift { modifiers |= UInt32(shiftKey) }
        return HotkeyTapCombo(keyCode: UInt32(keyCode), modifiers: modifiers, keyTitle: "Key \(keyCode)")
    }
}

/// Only the actions applied, never the text that triggered them.
struct LayoutSwitchIslandStatus: Equatable {
    /// The destination code is present only if the input source changed.
    let label: String?
    var undoable: Bool
    var token: Int
    var action: SwitchKeyOutcome.Action = .correction(.layout)

    var accessibilityLabel: String {
        var changes: [String] = []
        switch action {
        case .correction(let applied):
            if let label { changes.append("Layout switched to \(label).") }
            if applied.contains(.typos) { changes.append("Typo corrected.") }
            if applied.contains(.punctuation) { changes.append("Punctuation corrected.") }
            if changes.isEmpty { changes.append("Letter corrected.") }
        case .undoEarlier:
            changes.append("Earlier words restored.")
        case .undo:
            changes.append("Correction undone.")
            if let label { changes.append("Layout restored to \(label).") }
        }
        if undoable {
            changes.append(action == .undoEarlier ? "Backspace restores the last word." : "Backspace takes it back.")
        }
        return changes.joined(separator: " ")
    }
}

/// A click or the next key removes just the Backspace hint. It must not
/// replace a writing indicator with the current language or revive a timeout.
struct TypeHelperFeedback {
    private var token = 0
    private var pending: (status: LayoutSwitchIslandStatus, expires: TimeInterval)?

    mutating func receive(_ outcome: SwitchKeyOutcome, languages: [String],
                          now: TimeInterval) -> LayoutSwitchIslandStatus? {
        if let edit = outcome.edit, let action = outcome.action {
            guard languages.indices.contains(edit.layout) else { return nil }
            // The first step of a two-step undo keeps the last word and its layout.
            let keepsLanguage = outcome.keepsLayout || action == .undoEarlier
            token += 1
            let status = LayoutSwitchIslandStatus(label: keepsLanguage ? nil : languages[edit.layout].uppercased(),
                                                  undoable: edit.undoable, token: token, action: action)
            pending = edit.undoable ? (status, now + SwitchSession.undoWindow) : nil
            return status
        }
        guard outcome.undoEnded, let last = pending else { return nil }
        pending = nil
        guard now < last.expires else { return nil }
        token += 1
        var status = last.status
        status.undoable = false
        status.token = token
        return status
    }
}

/// Settings -> Features -> Type Helper, off by default. Keep Switch's
/// existing identifiers, preferences, word lists and manual shortcut.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
@MainActor
final class LayoutSwitchController: ObservableObject {
    enum State: Equatable {
        case off
        case working
        /// macOS refused the key tap.
        case needsKeyboardControl
        /// None of the selected corrections has a usable input source.
        case needsLayouts
        /// Another layout switcher is running; two would fight over the text.
        case pausedBy(String)
    }

    static let shared = LayoutSwitchController()
    static let defaultsKey = "sidekey.preferences.layoutSwitch"
    nonisolated static let exceptionsKey = "sidekey.preferences.layoutSwitchExceptions"
    nonisolated static let flipShortcutKey = "sidekey.preferences.layoutSwitchFlipShortcut"
    nonisolated static let alwaysKey = "sidekey.preferences.layoutSwitchAlways"
    static let languageKey = "sidekey.preferences.layoutSwitchLanguage"
    static let automaticLayoutKey = "sidekey.preferences.layoutSwitchAutomatic"
    static let typosKey = "sidekey.preferences.layoutSwitchTypos"
    static let punctuationKey = "sidekey.preferences.layoutSwitchPunctuation"

    /// Apps where a "word" is a command, a path or a password: Switch stays out.
    static let quietApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "com.mitchellh.ghostty", "co.zeit.hyper",
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed",
        "com.apple.dt.Xcode", "com.sublimetext.4", "com.jetbrains.intellij", "com.jetbrains.pycharm",
        "com.jetbrains.WebStorm", "com.jetbrains.goland", "com.jetbrains.CLion",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.parallels.desktop.console",
        "com.vmware.fusion",
    ]
    /// Other layout switchers, by bundle identifier prefix.
    nonisolated static let otherSwitchers: [(prefix: String, name: String)] = [
        ("ru.yandex.desktop.PuntoSwitcher", "Punto Switcher"),
        ("com.caramba-switcher", "Caramba Switcher"),
        ("net.caramba", "Caramba Switcher"),
    ]

    @Published private(set) var isEnabled: Bool
    @Published private(set) var corrections: TypeHelperOptions
    var activeCorrections: TypeHelperOptions { isEnabled ? corrections : [] }
    @Published private(set) var state: State = .off
    @Published private(set) var exceptions: [String]
    /// An explicit second language takes precedence over automatic selection.
    @Published private(set) var language: String?
    /// Words always turned to the other layout, as typed.
    @Published private(set) var always: [String]
    /// The keys that turn the last word by hand.
    @Published private(set) var flipShortcut: SwitchShortcut
    /// A replacement the person took back twice: the screen offers to keep it as typed.
    @Published private(set) var suggestion: SwitchSuggestion?
    /// Just saved from the question: shown for a moment with Undo.
    @Published private(set) var confirmed: SwitchSuggestion?
    /// The question leaves by itself: no answer is "not now".
    static let questionSeconds: TimeInterval = 7
    static let confirmationSeconds: TimeInterval = 2.5
    private var questionToken = 0

    private let defaults: UserDefaults
    private let hotkeys: HotkeyPreferences
    private var subscriptions = Set<AnyCancellable>()
    private let tap: SwitchKeyTapping
    private var localEditor: SwitchLocalEditor?
    var recordingFlipShortcut = false {
        didSet { if recordingFlipShortcut { localEditor?.forget() } }
    }
    private let loadModels: @Sendable (String) -> [LayoutLanguageModel]?
    private let enabledSources: @MainActor () -> [SwitchInputSource]
    /// The language the loaded tables are for.
    private var modelsLanguage: String?
    private var pair: [SwitchInputSource] = []
    var singleLanguage: String? { pair.count == 1 ? pair.first?.language : nil }
    private var models: [LayoutLanguageModel]?
    private var loading = false
    private var showStatus: (@MainActor (LayoutSwitchIslandStatus) -> Void)?
    private var feedback = TypeHelperFeedback()
    private var observers: [NSObjectProtocol] = []
    private var lastFrontPID: pid_t?

    init(defaults: UserDefaults = .standard,
         tap: SwitchKeyTapping? = nil,
         enabledSources: @escaping @MainActor () -> [SwitchInputSource] = { SwitchSystemLayouts.enabled() },
         loadModels: (@Sendable (String) -> [LayoutLanguageModel]?)? = nil) {
        self.defaults = defaults
        self.enabledSources = enabledSources
        hotkeys = defaults === UserDefaults.standard ? .shared : HotkeyPreferences(defaults: defaults)
        self.tap = tap ?? SwitchKeyTap()
        self.loadModels = loadModels ?? { LayoutSwitchController.bundledModels(language: $0) }
        language = defaults.string(forKey: Self.languageKey)
        // Switch had only the master key. Upgrading an existing choice,
        // including a paused one, must not opt anyone into editing text.
        let legacy = defaults.object(forKey: Self.defaultsKey) != nil
            && [Self.automaticLayoutKey, Self.typosKey, Self.punctuationKey].allSatisfy { defaults.object(forKey: $0) == nil }
        var saved: TypeHelperOptions = legacy ? .layout : .all
        if defaults.object(forKey: Self.automaticLayoutKey) as? Bool == false { saved.remove(.layout) }
        if defaults.object(forKey: Self.typosKey) as? Bool == false { saved.remove(.typos) }
        if defaults.object(forKey: Self.punctuationKey) as? Bool == false { saved.remove(.punctuation) }
        isEnabled = !saved.isEmpty && defaults.bool(forKey: Self.defaultsKey)
        corrections = saved.isEmpty ? .all : saved
        exceptions = defaults.stringArray(forKey: Self.exceptionsKey) ?? []
        always = defaults.stringArray(forKey: Self.alwaysKey) ?? []
        flipShortcut = Self.savedFlipShortcut(in: defaults)
    }

    static func savedFlipShortcut(in defaults: UserDefaults) -> SwitchShortcut {
        defaults.data(forKey: Self.flipShortcutKey)
            .flatMap { try? JSONDecoder().decode(SwitchShortcut.self, from: $0) }
            .flatMap { $0.isUsable ? $0 : nil } ?? .standard
    }

    /// Sync has already written defaults. Refresh both lists before the next
    /// local edit saves them together. This Mac keeps its language and enable flag.
    func reloadSyncedPreferences() {
        exceptions = defaults.stringArray(forKey: Self.exceptionsKey) ?? []
        always = defaults.stringArray(forKey: Self.alwaysKey) ?? []
        flipShortcut = Self.savedFlipShortcut(in: defaults)
        updateSessionPreferences()
    }

    /// Launch and the permission repair call this; the tap is installed only
    /// while the setting is on.
    func start(showStatus: @escaping @MainActor (LayoutSwitchIslandStatus) -> Void) {
        self.showStatus = showStatus
        observeSystem()
        guard isEnabled, state != .working else { return }
        listen()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled { saveCorrections() }
        defaults.set(enabled, forKey: Self.defaultsKey)
        if enabled {
            listen()
        } else {
            stopListening()
            state = .off
        }
    }

    private func saveCorrections() {
        defaults.set(corrections.contains(.layout), forKey: Self.automaticLayoutKey)
        defaults.set(corrections.contains(.typos), forKey: Self.typosKey)
        defaults.set(corrections.contains(.punctuation), forKey: Self.punctuationKey)
    }

    func setCorrection(_ option: TypeHelperOptions, enabled: Bool) {
        let next = enabled ? activeCorrections.union(option) : activeCorrections.subtracting(option)
        guard next != activeCorrections else { return }
        guard !next.isEmpty else { setEnabled(false); return }
        let changedMode = corrections.contains(.layout) != next.contains(.layout)
        corrections = next
        guard isEnabled else { setEnabled(true); return }
        saveCorrections()
        if changedMode, pair.count == 2, preferredLanguage(in: availableLanguages) != pair[1].language {
            stopListening()
            listen()
            return
        }
        if state == .needsLayouts || (singleLanguage != nil && next.writing == nil) {
            listen()
            return
        }
        updateContext { session in
            session.forget()
            session.automaticLayout = next.contains(.layout)
            session.writing = next.writing
        }
    }

    /// Settings shows the switch: a tap macOS refused earlier may be allowed now.
    func retryIfNeeded() {
        guard isEnabled, state != .working else { return }
        listen()
    }

    /// Quit and monitor rebuilds. The setting stays.
    func stop() {
        stopListening()
        if isEnabled { state = .needsKeyboardControl } else { state = .off }
    }

    /// Use the same physical-key identity as Hotkeys, excluding Switch's
    /// own row. Older settings may already overlap an application shortcut.
    private func available(_ shortcut: SwitchShortcut) -> Bool {
        var configuration = hotkeys.configuration
        configuration.switchFlipShortcut = nil
        let combo = shortcut.combo
        guard shortcut.isUsable else { return false }
        return !configuration.assignments.contains { $0.binding.conflictKey == .combo(combo) }
    }

    var flipConflict: Bool { isEnabled && !available(flipShortcut) }

    private func syncFlipShortcut() {
        let enabled = available(flipShortcut)
        tap.withSession {
            $0.flipShortcut = flipShortcut
            $0.flipEnabled = enabled
        }
    }

    @discardableResult
    func setFlipShortcut(_ shortcut: SwitchShortcut) -> Bool {
        guard available(shortcut) else { return false }
        flipShortcut = shortcut
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: Self.flipShortcutKey)
        syncFlipShortcut()
        return true
    }

    /// The shortcut as keycaps, with the key's English label.
    var flipKeycaps: [String] {
        let press = LayoutKeyPress(key: flipShortcut.keyCode, shift: false)
        let printed = (pair.first?.layout ?? SwitchSystemLayouts.pair()?.first?.layout)?.render([press]) ?? ""
        let label: String
        switch flipShortcut.keyCode {
        case SwitchSession.spaceKey: label = "Space"
        case SwitchSession.backspaceKey: label = "\u{232B}"
        case 36: label = "\u{21A9}"
        case 48: label = "Tab"
        default: label = printed.trimmingCharacters(in: .whitespaces).isEmpty ? "Key \(flipShortcut.keyCode)" : printed.uppercased()
        }
        return flipShortcut.keycaps(key: label)
    }

    /// The supported languages the person has a layout for.
    var availableLanguages: [String] { SwitchSystemLayouts.available(in: enabledSources()) }

    /// English and Russian have writing rules. When no second language
    /// was selected, an unrelated keyboard must not hide Russian from
    /// someone using only writing corrections.
    func preferredLanguage(in languages: [String]) -> String? {
        if let language, languages.contains(language) { return language }
        if !corrections.contains(.layout), languages.contains("ru") { return "ru" }
        return languages.first
    }

    /// The language Switch works with now, chosen or found.
    var currentLanguage: String? {
        guard singleLanguage == nil else { return nil }
        return pair.count == 2 ? pair[1].language : preferredLanguage(in: availableLanguages)
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    func setLanguage(_ code: String) {
        guard code != language || pair.count != 2 || pair[1].language != code else { return }
        language = code
        defaults.set(code, forKey: Self.languageKey)
        guard isEnabled else { return }
        stopListening()
        listen()
    }

    func addException(_ word: String) {
        // A replacement can cover several words; each is kept as typed on its own.
        let words = word.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        for word in words where !exceptions.contains(word) { exceptions.append(word) }
        // A word is in one list only.
        always.removeAll(where: words.contains)
        saveExceptions()
    }

    /// Adds a word, as typed, to "Always replace". False when it reads the
    /// same in both layouts or cannot be typed in either.
    @discardableResult
    func addAlways(_ word: String) -> Bool {
        var word = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !word.isEmpty, !word.contains(where: \.isWhitespace), let other = counterpart(of: word) else { return false }
        // The person may enter the word they want ("crm") instead of how it
        // comes out ("скь"): a known word whose other reading is not a word
        // is the wanted one, and the list keeps what is typed by mistake.
        if let models, models.contains(where: { $0.knows(word) }),
           !models.contains(where: { $0.knows(other.lowercased()) }) {
            word = other.lowercased()
        }
        if !always.contains(word) { always.append(word) }
        exceptions.removeAll { $0 == word }
        saveExceptions()
        return true
    }

    func removeAlways(_ word: String) {
        always.removeAll { $0 == word }
        saveExceptions()
    }

    /// What `typed` becomes in the other layout of the pair ("ддь" -> "llm");
    /// nil when it is not typed on single keys of one layout or stays the same.
    func counterpart(of typed: String) -> String? {
        let layouts = (pair.isEmpty ? SwitchSystemLayouts.pair() ?? [] : pair).map(\.layout)
        guard layouts.count == 2 else { return nil }
        return Self.counterpart(of: typed, layouts: layouts)
    }

    nonisolated static func counterpart(of typed: String, layouts: [KeyboardLayout]) -> String? {
        // The layout whose letters these are comes first, so a word is not
        // read through the punctuation keys of the other one.
        for index in [0, 1] {
            guard let presses = layouts[index].presses(typing: typed) else { continue }
            let other = layouts[1 - index].render(presses)
            if other != typed, !other.isEmpty { return other }
        }
        for index in [0, 1] {
            guard let presses = layouts[index].presses(typing: typed.lowercased()) else { continue }
            let other = layouts[1 - index].render(presses)
            if other != typed.lowercased(), !other.isEmpty { return other }
        }
        return nil
    }

    func removeException(_ word: String) {
        exceptions.removeAll { $0 == word }
        saveExceptions()
    }

    private enum QuestionEnd { case accepted, declined, timedOut, interrupted }

    func answerSuggestion(_ yes: Bool, timedOut: Bool = false) {
        endQuestion(yes ? .accepted : (timedOut ? .timedOut : .declined))
    }

    private func endQuestion(_ reason: QuestionEnd) {
        guard let asked = suggestion else { return }
        questionToken += 1
        suggestion = nil
        tap.withSession {
            $0.asking = false
            // A higher-priority prompt gave the user no chance to answer.
            switch reason {
            case .declined, .timedOut: $0.questionEnded(typed: asked.typed, declined: reason == .declined)
            case .accepted, .interrupted: break
            }
        }
        guard reason == .accepted else { return }
        addException(asked.typed)
        confirmed = asked
        let token = questionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmationSeconds) { [weak self] in
            guard let self, self.questionToken == token else { return }
            self.confirmed = nil
        }
    }

    func undoConfirmed() {
        guard let saved = confirmed else { return }
        questionToken += 1
        confirmed = nil
        for word in saved.typed.lowercased().split(whereSeparator: \.isWhitespace) { removeException(String(word)) }
    }

    /// The pointer is over the question: it stays while it is looked at, and
    /// the whole wait starts again when the pointer leaves.
    func holdQuestion(_ hovering: Bool) {
        guard suggestion != nil else { return }
        questionToken += 1
        if !hovering { startQuestionTimer() }
    }

    private func startQuestionTimer() {
        let token = questionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.questionSeconds) { [weak self] in
            guard let self, self.questionToken == token else { return }
            self.answerSuggestion(false, timedOut: true)
        }
    }

    func ask(_ asked: SwitchSuggestion) {
        guard suggestion == nil, !AppState.shared.caseApprovalActive, !AppState.shared.agentApprovalActive,
              !AppState.shared.adaptiveCardAttached else { return }
        questionToken += 1
        confirmed = nil
        suggestion = asked
        let confirmations = hotkeys.confirmations
        tap.withSession {
            $0.confirmations = confirmations
            $0.asking = true
        }
        startQuestionTimer()
    }

    private func saveExceptions() {
        defaults.set(exceptions, forKey: Self.exceptionsKey)
        defaults.set(always, forKey: Self.alwaysKey)
        updateSessionPreferences()
    }

    private func updateSessionPreferences() {
        let saved = Set(exceptions)
        let forced = Set(always)
        let shortcut = flipShortcut
        let enabled = available(shortcut)
        tap.withSession {
            $0.exceptions = saved
            $0.forced = forced
            $0.flipShortcut = shortcut
            $0.flipEnabled = enabled
        }
    }

    /// `defaults write com.rootwise.sidekey sidekey.debug.layoutSwitchDiagnostics -bool true`
    /// turns on the counts line on the Switch screen and its copy in the
    /// defaults, for finding a miss. Off for everyone else: rule names and
    /// numbers only, but nothing about typing is kept without being asked.
    static let diagnosticsKey = "sidekey.debug.layoutSwitchDiagnostics"
    var diagnosticsOn: Bool { defaults.bool(forKey: Self.diagnosticsKey) }

    /// Where key presses ended, as counts: "events 120 · keys 98 · spaces 17 · retyped 3".
    func diagnostics() -> String {
        var counts: [String: Int] = [:]
        var active = -1
        var trace: [String] = []
        tap.withSession { counts = $0.counts; active = $0.activeLayout; trace = $0.trace }
        writeDiagnostic(trace.joined(separator: " | "), forKey: "sidekey.debug.layoutSwitchTrace")
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        let order = ["keys", "spaces", "retyped", "polled", "eventDisagrees", "paused", "otherLayout", "shortcut", "notText", "capsLock", "forgot"]
        let parts = order.compactMap { name in counts[name].map { "\(name) \($0)" } }
        let line = (["state \(state)", "events \(tap.eventCount)"] + parts
            + ["core \(active)", "layout \(SwitchSystemLayouts.currentID() ?? "-")", "pair \(pair.map(\.id).joined(separator: "+"))",
               "front \(front)"]).joined(separator: " · ")
        writeDiagnostic(line, forKey: "sidekey.debug.layoutSwitch")
        return line
    }

    /// Even a same-value write wakes every defaults observer, including settings history.
    /// Read the stored value so the next tick also repairs a removed or edited entry.
    private func writeDiagnostic(_ value: String, forKey key: String) {
        if let stored = defaults.object(forKey: key) as? String, stored.utf8.elementsEqual(value.utf8) { return }
        defaults.set(value, forKey: key)
    }

    // MARK: - Listening

    private func listen() {
        guard isEnabled else { return }
        let sources = enabledSources()
        let preferred = preferredLanguage(in: SwitchSystemLayouts.available(in: sources))
        if let both = SwitchSystemLayouts.pair(language: preferred, in: sources) {
            pair = both
        } else if let one = sources.first(where: {
            $0.language == "en" || ($0.language == "ru" && SwitchSystemLayouts.offers($0))
        }) {
            pair = [one]
        } else {
            pair = []
        }
        let canSwitch = pair.count == 2
        if hotkeys.typeHelperHasLayoutPair != canSwitch { hotkeys.typeHelperHasLayoutPair = canSwitch }
        guard canSwitch || (singleLanguage != nil && corrections.writing != nil) else {
            stopListening()
            state = .needsLayouts
            return
        }
        // The scorer has two readings of a key. With one keyboard, both
        // readings are identical. Keep only real sources in the controller,
        // and never intercept the manual layout shortcut in this mode.
        let pair = canSwitch ? self.pair : [self.pair[0], self.pair[0]]
        guard let models, modelsLanguage == pair[1].language else {
            loadModelsThenListen(pair[1].language)
            return
        }
        let active = pair.firstIndex { $0.id == SwitchSystemLayouts.currentID() }
        let readings = singleLanguage == "ru" ? [models[1], models[1]] : models
        let switcher = LayoutSwitcher(layouts: pair.map(\.layout), models: readings, active: active ?? 0,
                                      nativeLanguage: pair[1].language)
        if tap is SwitchKeyTap, defaults === UserDefaults.standard {
            switcher.writingPredictor = LocalWritingPredictor()
        }
        let session = SwitchSession(switcher: switcher, hasSecondLayout: canSwitch)
        session.automaticLayout = corrections.contains(.layout)
        session.writing = corrections.writing
        session.exceptions = Set(exceptions)
        session.forced = Set(always)
        session.flipShortcut = flipShortcut
        session.flipEnabled = available(flipShortcut)
        if active == nil { session.systemLayoutChanged(to: nil) }
        // Until focus is resolved, no event (including a key in a secret field)
        // should reach the new session.
        session.destination = .paused
        let started = tap.start(
            session: session,
            select: { [weak self] index in self?.select(index) },
            applied: { [weak self] outcome in self?.applied(outcome) },
            onFailure: { [weak self] in
                self?.stopListening()
                self?.state = .needsKeyboardControl
            })
        state = started ? .working : .needsKeyboardControl
        if started {
            updatePause()
            localEditor = SwitchLocalEditor(
                tap: tap,
                blocked: { [weak self] in self?.state != .working || self?.recordingFlipShortcut != false },
                layout: { [weak self] in self?.currentLayoutIndex },
                select: { [weak self] in self?.select($0) },
                applied: { [weak self] in self?.applied($0) })
            SwitchLocalEditor.active = localEditor
        }
        startDiagnostics()
    }

    /// The two frequency tables are read off the main thread, once.
    private func loadModelsThenListen(_ language: String) {
        guard !loading else { return }
        loading = true
        let load = loadModels
        Task.detached(priority: .userInitiated) {
            let loaded = load(language)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.loading = false
                guard self.isEnabled else { return }
                guard let loaded else {
                    self.state = .needsLayouts
                    return
                }
                self.models = loaded
                self.modelsLanguage = language
                self.listen()
            }
        }
    }

    private var diagnosticsTimer: Timer?
    private var layoutPoll: Timer?

    private var currentLayoutIndex: Int? {
        let id = SwitchSystemLayouts.currentID()
        return pair.firstIndex { $0.id == id }
    }

    private func pollLayout() {
        guard state == .working || isPausedByOther else { return }
        let index = currentLayoutIndex
        updateContext { $0.syncSystemLayout(index) }
    }

    /// With the debug switch on, the counts are refreshed every few seconds.
    private func startDiagnostics() {
        guard diagnosticsTimer == nil else { return }
        if !diagnosticsOn {
            defaults.removeObject(forKey: "sidekey.debug.layoutSwitchTrace")
            defaults.removeObject(forKey: "sidekey.debug.layoutSwitch")
        }
        diagnosticsTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.diagnosticsOn == true { _ = self?.diagnostics() } }
        }
        // macOS is asked which layout is active a few times a second too: its
        // notification can be missed, and nothing else is a reliable source.
        layoutPoll = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollLayout() }
        }
    }

    private func stopListening() {
        localEditor = nil
        tap.stop()
        applied(SwitchKeyOutcome(undoEnded: true))
        // Off means nothing runs: no tap and no timers.
        diagnosticsTimer?.invalidate()
        diagnosticsTimer = nil
        layoutPoll?.invalidate()
        layoutPoll = nil
    }

    private func select(_ index: Int) {
        guard pair.count == 2, pair.indices.contains(index) else { return }
        SwitchSystemLayouts.select(pair[index])
    }

    private func applied(_ outcome: SwitchKeyOutcome) {
        if let answer = outcome.answer { answerSuggestion(answer) }
        if let asked = outcome.suggestion { ask(asked) }
        if let status = feedback.receive(outcome, languages: pair.map(\.language),
                                         now: ProcessInfo.processInfo.systemUptime) {
            showStatus?(status)
        }
    }

    // MARK: - What macOS and other apps do

    private func observeSystem() {
        guard observers.isEmpty else { return }
        AppState.shared.$caseApprovalActive.combineLatest(AppState.shared.$agentApprovalActive)
            .sink { [weak self] activeCase, activeAgent in
                if activeCase || activeAgent { self?.endQuestion(.interrupted) }
            }
            .store(in: &subscriptions)
        hotkeys.$confirmations.removeDuplicates().sink { [weak self] shortcuts in
            self?.tap.withSession { $0.confirmations = shortcuts }
        }.store(in: &subscriptions)
        hotkeys.objectWillChange.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isEnabled else { return }
                self.syncFlipShortcut()
                self.objectWillChange.send()
            }
            .store(in: &subscriptions)
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemLayoutChanged() }
            })
        observers.append(distributed.addObserver(
            forName: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutsChanged() }
            })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePause(for: name) }
            })
        }
        // One of Whytap's own windows took or gave up the keyboard.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePause(for: name) }
            })
        }
    }

    private func systemLayoutChanged() {
        guard state == .working || isPausedByOther else { return }
        let index = currentLayoutIndex
        updateContext { $0.systemLayoutChanged(to: index) }
    }

    /// The person added or removed a layout in System Settings.
    private func layoutsChanged() {
        guard isEnabled else { return }
        stopListening()
        listen()
    }

    private var isPausedByOther: Bool {
        if case .pausedBy = state { return true }
        return false
    }

    /// Another app came to the front, started or quit.
    private func updatePause(for notification: Notification.Name? = nil) {
        guard isEnabled, state == .working || isPausedByOther else { return }
        let other = Self.otherSwitcher(among: NSWorkspace.shared.runningApplications.map {
            (bundleID: $0.bundleIdentifier, name: $0.localizedName)
        })
        let front = NSWorkspace.shared.frontmostApplication
        let destination = Self.destination(front: front?.bundleIdentifier,
                                           ownsKeyboard: NSApp.keyWindow != nil || DropLocalEditor.keyWindow != nil,
                                           otherSwitcher: other != nil)
        updateDestination(destination, frontPID: front?.processIdentifier, other: other, for: notification)
    }

    func updateDestination(_ destination: SwitchSession.Destination, frontPID: pid_t?,
                           other: String? = nil, for notification: Notification.Name?) {
        let appListChanged = notification == NSWorkspace.didLaunchApplicationNotification
            || notification == NSWorkspace.didTerminateApplicationNotification
        let sameApp = (frontPID ?? 0) > 0 && frontPID == lastFrontPID
        lastFrontPID = frontPID
        // Login items can launch or quit in the middle of a word. Reassigning
        // the same destination would discard it and invalidate an edit in flight.
        // A paused destination still needs to report the current switcher.
        if appListChanged && sameApp && destination != .paused {
            var unchanged = false
            tap.withSession { unchanged = $0.destination == destination }
            if unchanged { return }
        }
        state = other.map { .pausedBy($0) } ?? .working
        var ended = false
        tap.withSession { session in
            ended = session.canTakeBack
            session.destination = destination
        }
        if ended { applied(SwitchKeyOutcome(undoEnded: true)) }
    }

    /// A manual input-source change can also retire an undo without a key press.
    private func updateContext(_ change: (SwitchSession) -> Void) {
        var ended = false
        tap.withSession { session in
            let before = session.canTakeBack
            change(session)
            ended = before && !session.canTakeBack
        }
        if ended { applied(SwitchKeyOutcome(undoEnded: true)) }
    }

    /// Nonactivating panels take the keyboard while the previous app stays
    /// frontmost. Its exclusions still apply when it gets focus back.
    static func destination(front: String?, ownsKeyboard: Bool, otherSwitcher: Bool) -> SwitchSession.Destination {
        if otherSwitcher { return .paused }
        if ownsKeyboard { return .local }
        if let front, front == Bundle.main.bundleIdentifier || quietApps.contains(front) { return .paused }
        return .external
    }

    /// The name of a running layout switcher, by bundle identifier or app name.
    nonisolated static func otherSwitcher(among apps: [(bundleID: String?, name: String?)]) -> String? {
        for app in apps {
            if let id = app.bundleID, let known = otherSwitchers.first(where: { id.hasPrefix($0.prefix) }) {
                return known.name
            }
            if let name = app.name, name.contains("Punto Switcher") || name.contains("Caramba") { return name }
        }
        return nil
    }

    // MARK: - Models

    /// The frequency tables shipped in the app bundle.
    nonisolated static func bundledModels(language: String, bundle: Bundle = .main) -> [LayoutLanguageModel]? {
        var models: [LayoutLanguageModel] = []
        for language in ["en", language] {
            if language == "en", let english = models.first { return [english, english] }
            guard let url = bundle.url(forResource: language, withExtension: "tsv.deflate", subdirectory: "Switch"),
                  let packed = try? Data(contentsOf: url),
                  let data = try? (packed as NSData).decompressed(using: .zlib) as Data,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            let forms = language == "ru" ? bundle.url(forResource: "ru", withExtension: "forms", subdirectory: "Switch") : nil
            func spellingData(_ ext: String) -> Data? {
                guard language == "ru" || language == "en",
                      let url = bundle.url(forResource: language, withExtension: ext, subdirectory: "Switch") else { return nil }
                return try? Data(contentsOf: url)
            }
            let pairs = spellingData("pairs.deflate").flatMap { try? ($0 as NSData).decompressed(using: .zlib) as Data }
            models.append(LayoutLanguageModel(tsv: text, russianForms: forms.flatMap { try? Data(contentsOf: $0) },
                                              modernForms: spellingData("modern"),
                                              pairs: pairs.flatMap { String(data: $0, encoding: .utf8) },
                                              context: spellingData("context"), ranker: spellingData("ranker")))
        }
        return models
    }
}
