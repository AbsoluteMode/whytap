import AppKit
import Carbon.HIToolbox
import Combine

/// One draft in one visible cell. Releasing keys only previews a binding.
/// Confirmation revalidates against the current Hotkeys configuration.
// WHY: docs/decisions/2026-12-15-hover-set-hotkey.md
@MainActor
final class IslandHoverHotkeyEditor: ObservableObject {
    enum Action { case cancel, confirm }

    let tool: HoverTool
    let surface: IslandHoverHitTargetID.Surface
    let preferences: HotkeyPreferences
    private let recording = HotkeyRecordingSession<HoverTool>()
    private var original: HotkeyShortcut?
    private var monitor: Any?
    private let finished: () -> Void
    @Published private(set) var keys: [KeycapContent] = []
    @Published private(set) var draft: HotkeyShortcut?
    @Published private(set) var warning: String?
    @Published private(set) var focused: Action?
    private var pendingEdgeEnter: UInt16?

    init(tool: HoverTool, surface: IslandHoverHitTargetID.Surface, preferences: HotkeyPreferences,
         finished: @escaping () -> Void) {
        self.tool = tool
        self.surface = surface
        self.preferences = preferences
        self.original = preferences.toolShortcuts[tool]
        self.finished = finished
    }

    var title: String { HoverToolRegistry.info(for: tool).title }
    var canConfirm: Bool { draft != nil && warning == nil && recording.isRecording(tool) }

    /// Called only after the nonactivating island became key. The panel
    /// cancels on resignation, before another window takes keyboard input.
    func start(monitorsEvents: Bool) {
        recording.start(tool, current: nil, monitorsEvents: false, onStop: { [weak self] in
            self?.stop()
        }, onRegistered: { [weak self] code, modifiers, down in
            guard let self else { return }
            if down { self.clearPreview() }
            self.recording.handleRegistered(code: code, modifiers: modifiers, down: down)
            self.refresh()
        }) { [weak self] shortcut, _ in
            self?.preview(shortcut)
        }
        guard monitorsEvents else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        if monitor == nil { cancel() }
    }

    private func stop() {
        pendingEdgeEnter = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        finished()
    }

    func cancel() { recording.stop() }

    @discardableResult
    func handle(_ event: NSEvent) -> NSEvent? {
        guard recording.isRecording(tool) else { return event }
        let code = Int(event.keyCode)
        let bare = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        let enter = code == kVK_Return || code == kVK_ANSI_KeypadEnter
        if surface == .edgeShortcuts, enter {
            // Keep repeats inside the recorder until release. The picker below
            // it still owns the keyboard when the editor goes away.
            if event.type == .keyDown, !event.isARepeat {
                pendingEdgeEnter = bare && (canConfirm || focused == .cancel) ? event.keyCode : nil
            } else if event.type == .keyUp, pendingEdgeEnter == event.keyCode {
                pendingEdgeEnter = nil
                if bare { perform(focused ?? .confirm) }
            }
            return nil
        }
        if event.type == .keyDown || event.type == .flagsChanged { pendingEdgeEnter = nil }
        if event.type == .keyDown {
            // Tab is recordable from the empty field. Once released, Tab
            // moves between the review buttons.
            if code == kVK_Tab, bare, draft != nil, !recording.isBuilding {
                if !event.isARepeat { focused = focused == .confirm || !canConfirm ? .cancel : .confirm }
                return nil
            }
            if bare, let focused, code == kVK_Return || code == kVK_Space {
                if !event.isARepeat { perform(focused) }
                return nil
            }
            if enter { return nil }
            clearPreview()
        }
        let result = recording.handle(event)
        refresh()
        return result
    }

    private func refresh() {
        if recording.isBuilding { clearPreview() }
        keys = recording.contents
        if !recording.isBuilding && draft == nil && !keys.isEmpty {
            warning = "Include a key with the modifier."
        }
    }

    private func clearPreview() {
        pendingEdgeEnter = nil
        draft = nil
        warning = nil
        focused = nil
    }

    private func preview(_ shortcut: HotkeyShortcut) {
        draft = shortcut
        if shortcut == .holdSpace {
            warning = "Space is reserved for Drop."
        } else {
            let config = preferences.configuration.settingToolShortcut(shortcut, for: tool)
            warning = conflictWarning(config.conflicts)
        }
    }

    private func conflictWarning(_ conflicts: [HotkeyConflict]) -> String? {
        guard let conflict = conflicts.first else { return nil }
        let owner = conflict.actionTitles.first { $0 != title } ?? conflict.actionTitles.first ?? "another action"
        return "Used by \(owner). Try another shortcut."
    }

    func perform(_ action: Action) {
        if action == .cancel { cancel(); return }
        guard canConfirm, let draft else { return }
        if original != preferences.toolShortcuts[tool] {
            original = preferences.toolShortcuts[tool]
            warning = "Hotkey changed elsewhere. Record again."
            return
        }
        switch preferences.assignToolShortcut(draft, to: tool) {
        case .unchanged, .saved:
            cancel()
        case .conflict(let conflicts):
            warning = conflictWarning(conflicts) ?? "Couldn’t save. Try another shortcut."
        case .rejectedHoldSpace:
            warning = "Space is reserved for Drop."
        }
    }
}
