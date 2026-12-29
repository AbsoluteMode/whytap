import AppKit
import Carbon.HIToolbox
import SwiftUI

struct HelpHotkeyRowSpec: Equatable, Identifiable {
    var id: String { title }

    let title: String
    let detail: String
    let iconName: String
    let prefix: String?
    let contents: [KeycapContent]
    var arrowAction: ScreenshotEditorAction? = nil
}

enum HelpWindowContent {
    static let windowSize = CGSize(width: 784, height: 596)
    static let minimumSize = CGSize(width: 640, height: 400)
    /// The Help Center, where a user can ask a question (whytap.ai/help/).
    static let helpCenterURL = BuildConfig.helpCenterURL
    static let learningCenterURL = BuildConfig.landingURL.appendingPathComponent("blob/main/README.md")

    @MainActor
    static var hotkeyRows: [HelpHotkeyRowSpec] {
        hotkeyRows(for: .defaults)
    }

    /// Every assigned feature shortcut appears under its stable tool title.
    @MainActor
    static func hotkeyRows(
        for configuration: HotkeyConfiguration,
        includeAgent: Bool = true
    ) -> [HelpHotkeyRowSpec] {
        let rows = [
            HelpHotkeyRowSpec(
                title: "Drop — voice",
                detail: configuration.normalizedDropGesture == .hold
                    ? "In a text field, hold the shortcut to speak. Release to insert your text."
                    : "Click in a text field. Press once to speak, then press again to insert the text.",
                iconName: "mic",
                prefix: configuration.normalizedDropGesture.voiceTitle,
                contents: configuration.dropVoiceShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Agent — text",
                detail: "\(configuration.agentTextShortcut.title) — tap to open the input panel and type.",
                iconName: "sparkles",
                prefix: nil,
                contents: configuration.agentTextShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Agent — voice",
                detail: "\(configuration.agentVoiceShortcut.title) — \(configuration.agentVoiceGesture.voiceTitle.lowercased()) voice command.",
                iconName: "waveform",
                prefix: nil,
                contents: configuration.agentVoiceShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Google — text",
                detail: "\(configuration.googleSearchTextShortcut.title) — tap to open the search field and type.",
                iconName: "magnifyingglass",
                prefix: nil,
                contents: configuration.googleSearchTextShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Google — voice",
                detail: "\(configuration.googleSearchVoiceShortcut.title) — \(configuration.googleSearchVoiceGesture.voiceTitle.lowercased()) voice search.",
                iconName: "magnifyingglass",
                prefix: nil,
                contents: configuration.googleSearchVoiceShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Meeting record",
                detail: "Press once to start recording, even mid-call. Press again to stop.",
                iconName: "record.circle",
                prefix: nil,
                contents: configuration.meetingRecordShortcut.contents
            ),
            // Not a key: an audio file dropped on the island becomes a meeting.
            // WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
            HelpHotkeyRowSpec(
                title: "Meeting from a file",
                detail: "Drag an audio or video file onto the Whytap panel. Choose Transcribe for a transcript or Note to include meeting notes.",
                iconName: "waveform.badge.plus",
                prefix: nil,
                contents: [.symbol("arrow.down.doc", accessibilityLabel: "Drop an audio or video file on the Whytap panel")]
            ),
            HelpHotkeyRowSpec(
                title: "Agent close",
                detail: "Close the Agent response window.",
                iconName: "xmark.circle",
                prefix: nil,
                contents: configuration.agentCloseShortcut.contents
            ),
            HelpHotkeyRowSpec(title: "Agent — accept", detail: "Let the Agent do what its card shows.",
                              iconName: "checkmark.circle", prefix: nil, contents: HotkeyConfiguration.agentAccept.contents),
            HelpHotkeyRowSpec(title: "Agent — cancel", detail: "Refuse what the card shows. The Agent goes on without it.",
                              iconName: "xmark.circle", prefix: nil, contents: HotkeyConfiguration.agentDecline.contents),
            // Bare Escape is a fixed (non-configurable) close for the agent
            // answer window. While the window is up, Whytap registers a
            // scoped Escape interceptor, so the first press closes the answer
            // instead of reaching the app underneath.
            HelpHotkeyRowSpec(
                title: "Close",
                detail: "The first Escape closes the visible Agent answer. The next reaches your app.",
                iconName: "escape",
                prefix: nil,
                contents: [.text("Esc")]
            ),
            // Case Approve prompt: fixed physical keys (any layout), taken only
            // while a prompt is on screen, after 300 ms without key presses. One row
            // per answer so the caps never read as a chord.
            HelpHotkeyRowSpec(
                title: "Case — allow",
                detail: "Allow one use of the requested keys. On a deletion card, permanently delete the listed projects and keys.",
                iconName: "checkmark.circle",
                prefix: nil,
                contents: CaseApprovalKey.yes.contents
            ),
            HelpHotkeyRowSpec(
                title: "Case — deny",
                detail: "Decline key use or cancel deletion. Escape also cancels unless you’re editing the duration.",
                iconName: "xmark.octagon",
                prefix: nil,
                contents: CaseApprovalKey.no.contents
            ),
            HelpHotkeyRowSpec(
                title: "Case — allow for minutes",
                detail: "Edit the minutes, then press Return to finish editing. Use this shortcut to grant temporary access.",
                iconName: "timer",
                prefix: nil,
                contents: CaseApprovalKey.timed.contents
            ),
            HelpHotkeyRowSpec(
                title: "Connection — allow",
                detail: "Allow the app connection shown on the card. Case key access stays separate.",
                iconName: "checkmark.circle",
                prefix: nil,
                contents: [.text(CaseApprovalKey.yes.keycap)]
            ),
            HelpHotkeyRowSpec(
                title: "Connection — decline",
                detail: "Decline the app connection. Escape also declines.",
                iconName: "xmark.circle",
                prefix: nil,
                contents: [.text(CaseApprovalKey.no.keycap)]
            ),
            // Switch: fixed keys, taken only while Switch is on.
            // WHY: .project-docs/decisions/2026-11-29-layout-switch.md
            HelpHotkeyRowSpec(
                title: "Switch — take back",
                detail: "Right after Switch retypes a word, while the island shows the layout: the word and the layout return.",
                iconName: "delete.left",
                prefix: nil,
                contents: [.text("\u{232B}")]
            ),
            HelpHotkeyRowSpec(
                title: "Switch — turn the last word",
                detail: "Retypes the last word in the other layout. Backspace right after a change takes it back.",
                iconName: "arrow.left.arrow.right",
                prefix: nil,
                contents: LayoutSwitchController.shared.flipKeycaps.map { .text($0) }
            ),
            HelpHotkeyRowSpec(
                title: "Switch — stop replacing",
                detail: "While Switch asks under the island about a word you took back twice: leave that word as typed from now on.",
                iconName: "checkmark.circle",
                prefix: nil,
                contents: [.text("\u{2325}"), .text("Y")]
            ),
            HelpHotkeyRowSpec(
                title: "Switch — keep replacing",
                detail: "While Switch asks under the island: dismiss the question. It also leaves by itself.",
                iconName: "xmark.circle",
                prefix: nil,
                contents: [.text("\u{2325}"), .text("N")]
            ),
            HelpHotkeyRowSpec(
                title: "History — paste",
                detail: "Hover a card in the island’s History and press Return to paste it into the previously focused app. ⌘-click several cards first to paste them all in that order; a click then copies them all instead.",
                iconName: "return",
                prefix: nil,
                contents: [.text("\u{21A9}")]
            ),
            HelpHotkeyRowSpec(
                title: "Help",
                detail: "Open this window.",
                iconName: "questionmark.circle",
                prefix: nil,
                contents: [.text(HotkeyGlyph.option), .text("H")]
            ),
            HelpHotkeyRowSpec(title: "Search Help", detail: "Find an action, a question or a key combination in this window.",
                              iconName: "magnifyingglass", prefix: nil, contents: [.text(HotkeyGlyph.command), .text("F")]),
            HelpHotkeyRowSpec(title: "Close Help", detail: "Clear the search first. With an empty search, close this window.",
                              iconName: "escape", prefix: nil, contents: [.text("Esc")]),
            HelpHotkeyRowSpec(title: "History — clear selection", detail: "Unmark all selected entries in History.",
                              iconName: "checklist", prefix: nil, contents: [.text("Esc")]),
            HelpHotkeyRowSpec(
                title: "Useful Links — insert",
                detail: "Paste the selected link's URL into the previously focused app.",
                iconName: "square.and.arrow.down.on.square",
                prefix: nil,
                contents: configuration.usefulLinksInsertShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Useful Links — open",
                detail: "Open the selected link in the default browser.",
                iconName: "arrow.up.right.square",
                prefix: nil,
                contents: configuration.usefulLinksOpenShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Useful Links — down",
                detail: "Move the selection marker to the next link in the list.",
                iconName: "arrow.down",
                prefix: nil,
                contents: configuration.usefulLinksNextShortcut.contents
            ),
            HelpHotkeyRowSpec(
                title: "Useful Links — up",
                detail: "Move the selection marker to the previous link in the list.",
                iconName: "arrow.up",
                prefix: nil,
                contents: configuration.usefulLinksPreviousShortcut.contents
            )
        ] + toolHotkeyRows(for: configuration) + screenshotEditorRows(for: configuration)
        guard !includeAgent else { return rows }
        return rows.filter { $0.topic != .agent }
    }

    private static func toolHotkeyRows(for configuration: HotkeyConfiguration) -> [HelpHotkeyRowSpec] {
        HoverTool.allCases.compactMap { tool in
            guard let shortcut = configuration.toolShortcuts[tool], !tool.isComingSoon else { return nil }
            let info = HoverToolRegistry.info(for: tool)
            return HelpHotkeyRowSpec(title: "Tool — \(info.title)", detail: info.description,
                                     iconName: info.sfSymbol, prefix: nil, contents: shortcut.contents)
        }
    }

    private static func screenshotEditorRows(for configuration: HotkeyConfiguration) -> [HelpHotkeyRowSpec] {
        ScreenshotArrow.allCases.map { arrow in
            let action = configuration.screenshotArrowBindings[arrow]
            return HelpHotkeyRowSpec(title: "Screenshot — \(arrow.glyph)", detail: "\(action.title). Screenshot takes priority over Agent. Arrows can switch tools from a new empty label.",
                                     iconName: action.symbol, prefix: nil, contents: [.text(arrow.glyph)], arrowAction: action)
        } + ScreenshotEditorKeys.tools.map { entry in
            HelpHotkeyRowSpec(title: "Screenshot — \(entry.title)", detail: entry.tool == .text ? "Click inside the selection to type. Click a label to edit; drag its hover handle to move." : "While the screenshot editor is open.",
                              iconName: "viewfinder", prefix: nil, contents: [.text(entry.key.uppercased())])
        } + [
            HelpHotkeyRowSpec(title: "Screenshot — copy", detail: "Copy the edited image and finish capture.", iconName: "doc.on.doc", prefix: nil, contents: [.text(HotkeyGlyph.command), .text("C")]),
            HelpHotkeyRowSpec(title: "Screenshot — download", detail: "Download PNG to Downloads and show its filename.", iconName: "arrow.down.to.line", prefix: nil, contents: [.text(HotkeyGlyph.command), .text("S")]),
            HelpHotkeyRowSpec(title: "Screenshot — copy and close", detail: "After selecting an area, copy the edited image and close the editor. Waits for pending Blur or Download.", iconName: "return", prefix: nil, contents: [.text("Return")]),
            HelpHotkeyRowSpec(title: "Screenshot — new text line", detail: "Insert a line break while editing a label directly on the screenshot.", iconName: "textformat", prefix: nil, contents: [.text(HotkeyGlyph.shift), .text("Return")]),
            HelpHotkeyRowSpec(title: "Screenshot — move text", detail: "Tab to the visible label handle, then use arrows (Shift: 10 points). Return edits the label.", iconName: "arrow.up.and.down.and.arrow.left.and.right", prefix: nil, contents: [.text("←"), .text("↑"), .text("↓"), .text("→")]),
            HelpHotkeyRowSpec(title: "Screenshot — undo", detail: "Undo a crop or annotation.", iconName: "arrow.uturn.backward", prefix: nil, contents: [.text(HotkeyGlyph.command), .text("Z")]),
            HelpHotkeyRowSpec(title: "Screenshot — redo", detail: "Redo the last undone change.", iconName: "arrow.uturn.forward", prefix: nil, contents: [.text(HotkeyGlyph.command), .text(HotkeyGlyph.shift), .text("Z")]),
            HelpHotkeyRowSpec(title: "Screenshot — next control", detail: "Move focus to the next enabled toolbar or tool-settings control.", iconName: "arrow.right", prefix: nil, contents: [.text("Tab")]),
            HelpHotkeyRowSpec(title: "Screenshot — previous control", detail: "Move focus to the previous enabled toolbar or tool-settings control.", iconName: "arrow.left", prefix: nil, contents: [.text(HotkeyGlyph.shift), .text("Tab")]),
            HelpHotkeyRowSpec(title: "Screenshot — move crop", detail: "Shift-arrows move the crop 10 points; Option-arrows resize. Assign Move crop by clicking a shortcut pair in the screenshot toolbar.", iconName: "arrow.up.left.and.arrow.down.right", prefix: nil, contents: [.text(HotkeyGlyph.shift), .text("←"), .text("↑"), .text("↓"), .text("→")]),
            HelpHotkeyRowSpec(title: "Screenshot — cancel", detail: "Cancel the current text edit or drawing, then cancel capture.", iconName: "escape", prefix: nil, contents: [.text("Esc")]),
            HelpHotkeyRowSpec(title: "Screenshot — delete annotation", detail: "Remove the selected annotation.", iconName: "delete.left", prefix: nil, contents: [.text("Delete")])
        ]
    }
}

@MainActor
final class HelpWindowController: NSWindowController, NSWindowDelegate {
    private let navigation = HelpNavigation()

    init(openSettings: @escaping (HelpDestination) -> Void = { _ in }) {
        let window = HelpWindow(contentRect: NSRect(origin: .zero, size: HelpWindowContent.windowSize),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Whytap Help"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.navigation = navigation
        SidekeyWindowChrome.configureHoverOverlayPolicy(window)

        let hosting = NSHostingController(rootView: HelpView(
            navigation: navigation,
            openSettings: { [weak self] destination in
                // Help floats above normal windows. Never cover the destination.
                self?.close()
                openSettings(destination)
            },
            openLink: { [weak self] url in
                if NSWorkspace.shared.open(url) {
                    self?.close()
                } else {
                    self?.navigation.unopenedURL = url
                }
            }
        ))
        hosting.sizingOptions = []
        window.contentViewController = hosting
        window.contentMinSize = HelpWindowContent.minimumSize
        window.setContentSize(HelpWindowContent.windowSize)
    }

    required init?(coder: NSCoder) {
        fatalError("HelpWindowController only supports programmatic init.")
    }

    func show() {
        guard let window else { return }
        if let frame = SidekeyWindowChrome.preferredVisibleFrame(for: window) {
            // Include the title bar and respect a smaller display after moving.
            let size = window.frame.size
            let fitted = NSSize(width: min(size.width, frame.width), height: min(size.height, frame.height))
            if fitted != size { window.setFrame(NSRect(origin: window.frame.origin, size: fitted), display: false) }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        SidekeyWindowChrome.centerOnMainScreen(window)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        SidekeyWindowChrome.centerOnMainScreen(window)
        navigation.focusSearch()
    }

    func windowWillClose(_ notification: Notification) {
        navigation.select(.quick)
    }
}

@MainActor
final class HelpNavigation: ObservableObject {
    @Published var query = ""
    @Published private(set) var topic = HelpTopic.quick
    @Published var unopenedURL: URL?
    weak var searchField: NSSearchField?

    var isSearching: Bool { HelpSearch.hasQuery(query) }

    func select(_ topic: HelpTopic) {
        self.topic = topic
        query = ""
        unopenedURL = nil
    }

    func focusSearch() {
        searchField?.selectText(nil)
    }

    func cancel() {
        if query.isEmpty {
            searchField?.window?.performClose(nil)
        } else {
            query = ""
            focusSearch()
        }
    }
}

final class HelpWindow: NSWindow {
    weak var navigation: HelpNavigation?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
           event.keyCode == kVK_ANSI_F || event.charactersIgnoringModifiers?.lowercased() == "f" {
            navigation?.focusSearch()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { navigation?.cancel() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == kVK_Escape, event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct HelpView: View {
    let navigation: HelpNavigation
    let openSettings: (HelpDestination) -> Void
    let openLink: (URL) -> Void
    @ObservedObject private var hotkeys = HotkeyPreferences.shared
    @ObservedObject private var agentProviders = AgentProviderStore.shared
    // The last-word shortcut lives outside HotkeyPreferences.
    @ObservedObject private var layoutSwitch = LayoutSwitchController.shared

    var body: some View {
        HStack(spacing: 0) {
            HelpSidebar(navigation: navigation, openLink: openLink)
            MacSettingsTheme.sep.frame(width: 1)
            VStack(spacing: 0) {
                HelpToolbar(navigation: navigation, openSettings: openSettings)
                HelpReader(
                    navigation: navigation,
                    openSettings: openSettings,
                    rows: HelpWindowContent.hotkeyRows(
                        for: hotkeys.configuration,
                        includeAgent: agentProviders.activeProvider != nil
                    )
                )
            }
            .background(MacSettingsTheme.bgContent)
        }
    }
}
