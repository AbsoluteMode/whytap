import AppKit
import Combine
import SwiftUI

enum HistoryHoverContent {
    static func displayText(for card: HistoryStripCard) -> String {
        switch card {
        case .agent(let c):
            return c.responseMarkdown
        case .drop(let c):
            return c.formattedText
        case .clipboard(let c):
            switch c.payload {
            case .text(let s):
                return s
            case .image:
                return "Image"
            case .fileURLs(let urls):
                guard let first = urls.first else { return "Files" }
                if urls.count == 1 {
                    return first.lastPathComponent
                }
                return "\(first.lastPathComponent) and \(urls.count - 1) more"
            }
        }
    }
}

extension HistoryHoverContent {
    /// The one-line text a History row shows: lines trimmed, blank lines
    /// dropped, the rest joined by spaces. A copy that starts with a line
    /// break or indentation (common from web pages and code) used to leave
    /// the row blank or shifted. Copy and paste still use the full entry.
    // WHY: .project-docs/decisions/2026-11-21-history-backdrop-always.md
    static func rowText(for card: HistoryStripCard) -> String {
        displayText(for: card)
            .split(whereSeparator: \.isNewline)
            .map { line in
                let head = line.drop(while: \.isWhitespace)
                return String(head.reversed().drop(while: \.isWhitespace).reversed())
            }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

enum HistoryHoverVisualStyle {
    // Legacy rows have no shared optical backdrop. Preserve their readable
    // dark fill on older macOS; native panels use foreground lenses instead.
    static let rowIdleOpacity = 0.82
    static let rowHoverOpacity = 0.90
    static let hintOpacity = 0.82
    /// Marked rows use the island's switch blue.
    static let selectionColor = Color(red: 0.04, green: 0.52, blue: 1.0)
}

/// Keep the same local monitor for navigation and paste. The non-activating
/// panel does not reliably deliver Return to SwiftUI focus handlers.
@MainActor
final class HistoryHoverKeyMonitor: ObservableObject {
    enum Focus: Equatable {
        case header
        case row(HistoryStripCard)
    }

    /// nil follows the pointer. While navigating, a scroll can move rows under
    /// a stationary pointer without the user choosing a different card.
    @Published private(set) var keyboardFocus: Focus?
    private var pointerAtKeyPress: NSPoint?
    @Published var hoveredCard: HistoryStripCard?
    private(set) var cards: [HistoryStripCard] = []
    private(set) var mode: HistoryStripMode = .clipboard
    var onSelectMode: (HistoryStripMode) -> Void = { _ in }
    var selectedCards: () -> [HistoryStripCard] = { [] }
    @Published var canPaste = true
    var onClearSelection: () -> Void = {}
    var onPaste: ([HistoryStripCard]) -> Void = { _ in }
    private var monitor: Any?
    private var resignKey: AnyCancellable?
    @Published private(set) var pressedKey: KeycapContent?
    private var release: Task<Void, Never>?

    /// Refresh on repeat. A queued paste must never wait for this pulse.
    private func flash(_ key: KeycapContent) {
        release?.cancel()
        pressedKey = key
        release = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.pressedKey = nil
        }
    }

    private func resetFeedback() {
        release?.cancel()
        release = nil
        if pressedKey != nil { pressedKey = nil }
    }

    var activeCard: HistoryStripCard? {
        switch keyboardFocus {
        case .header: nil
        case .row(let card): card
        case nil: hoveredCard
        }
    }

    func followPointer(at location: NSPoint) {
        guard keyboardFocus != nil, location != pointerAtKeyPress else { return }
        keyboardFocus = nil
        resetFeedback()
    }

    func update(mode: HistoryStripMode, cards: [HistoryStripCard]) {
        if self.mode != mode { resetFeedback() }
        self.mode = mode
        // The previous feed can still be on screen while the next source loads.
        self.cards = cards.first?.source == mode ? cards : []
        if let hoveredCard, !self.cards.contains(hoveredCard) { self.hoveredCard = nil }
        if case .row(let card) = keyboardFocus, !self.cards.contains(card) { keyboardFocus = .header }
    }

    func start(acceptsWindow: @escaping (NSWindow?) -> Bool = { $0 is IslandPanel }) {
        guard monitor == nil else { return }
        resignKey = NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
            .sink { [weak self] note in
                if acceptsWindow(note.object as? NSWindow) { self?.resetFeedback() }
            }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // The local monitor also sees other Whytap windows and modal alerts.
            guard let self, NSApp.modalWindow == nil, acceptsWindow(event.window ?? NSApp.keyWindow)
            else { return event }
            return self.handle(keyCode: event.keyCode, modifiers: event.modifierFlags,
                               isRepeat: event.isARepeat) ? nil : event
        }
    }

    func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) -> Bool {
        let active = activeCard
        switch HistoryKeyDecision.action(keyCode: keyCode, hovered: active,
                                         selection: selectedCards(), canPaste: canPaste,
                                         modifiers: modifiers) {
        case .move(let step):
            pointerAtKeyPress = NSEvent.mouseLocation
            let current = active.flatMap { cards.firstIndex(of: $0) } ?? -1
            let next = max(-1, min(current + step, cards.count - 1))
            keyboardFocus = next < 0 ? .header : .row(cards[next])
            if next != current {
                flash(step > 0 ? HotkeyGlyph.chevronDown : HotkeyGlyph.chevronUp)
            }
        case .switchSource(let step):
            pointerAtKeyPress = NSEvent.mouseLocation
            keyboardFocus = .header
            let sources = HistoryHoverView.modeOrder
            guard let index = sources.firstIndex(of: mode) else { return true }
            // History remembers the last source, so either arrow should work
            // even when it opens on Agent or Clipboard.
            mode = sources[(index + step + sources.count) % sources.count]
            cards = []
            hoveredCard = nil
            flash(step > 0 ? HotkeyGlyph.chevronRight : HotkeyGlyph.chevronLeft)
            onSelectMode(mode)
        case .paste(let cards):
            guard !isRepeat else { return true }
            let enter = keyCode == HistoryKeyDecision.returnKeyCode || keyCode == HistoryKeyDecision.keypadEnterKeyCode
            flash(enter ? HistoryNavigationHints.enter : HotkeyGlyph.chevronLeft)
            let paste = onPaste
            DispatchQueue.main.async { paste(cards) }
        case .clearSelection:
            onClearSelection()
        case .handled:
            break
        case .pass:
            return false
        }
        return true
    }

    func stop() {
        resetFeedback()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        resignKey = nil
        hoveredCard = nil
        keyboardFocus = nil
        cards = []
    }
}

struct HistoryHoverView: View {
    static let visibleRowCount = 5
    static let modeOrder: [HistoryStripMode] = [.agent, .drop, .clipboard]
    static let rowHeight: CGFloat = 34
    static let rowSpacing: CGFloat = 6
    static let resultViewportHeight: CGFloat =
        rowHeight * CGFloat(visibleRowCount)
        + rowSpacing * CGFloat(visibleRowCount - 1)
    static let topPadding: CGFloat = 4
    static let hintHeight: CGFloat = 23
    static let edgeHintHeight: CGFloat = 34
    static let edgeInset: CGFloat = 8

    /// A constrained ScrollView can only report the old viewport. Instead the
    /// loaded feed drives both the visible plate and AppKit's pointer band.
    static func edgeHeight(count: Int, selected: Bool, canPaste: Bool) -> CGFloat {
        let footer = count > 0 || selected ? rowSpacing + (canPaste ? edgeHintHeight : hintHeight) : 0
        return 2 * edgeInset + rowHeight + rowSpacing + viewportHeight(forCardCount: count) + footer
    }

    /// Results viewport height for the rows the feed actually has (capped
    /// at `visibleRowCount`). A near-empty feed must not stretch to the
    /// full fixed window; zero cards keep one slot for the empty-state row.
    static func viewportHeight(forCardCount count: Int) -> CGFloat {
        let rows = max(1, min(count, visibleRowCount))
        return rowHeight * CGFloat(rows) + rowSpacing * CGFloat(rows - 1)
    }
    /// Fixed height of the full content stack (top padding + mode row +
    /// results viewport + hint row + the two inter-section gaps). The island
    /// hover band must be at least this tall while History is on screen.
    static let requiredContentHeight: CGFloat =
        topPadding + rowHeight + rowSpacing
        + resultViewportHeight + rowSpacing + hintHeight

    /// Name of the coordinate space the hovered row frames are reported
    /// in. Owned by `IslandView`'s hover zone, where the preview bubble
    /// overlay is anchored.
    static let hoverZoneSpaceName = "islandHoverZone"

    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var mode: HistoryStripMode
    let cards: [HistoryStripCard]
    let targetAppName: String?
    let onSelectMode: (HistoryStripMode) -> Void
    /// Copies the clicked row, or every ⌘-click-marked row in mark order.
    let onCopy: ([HistoryStripCard]) -> Void
    /// Reports the hovered row (and its frame in the island hover-zone
    /// space) when that row's content deserves a preview bubble; reports a
    /// `nil` frame on hover exit so the owner can clear matching state.
    let onPreviewAnchorChange: (HistoryStripCard, CGRect?) -> Void
    /// Pastes the hovered row, or every ⌘-click-marked row in mark order.
    let onPaste: ([HistoryStripCard]) -> Void
    var onEdgeBack: (() -> Void)? = nil
    /// Keep the previous footprint while the new tab loads, never its clickable rows.
    var pendingRowCount: Int? = nil
    var savedDropID: Int64? = nil
    var allowsKeyboardPaste = true
    /// Rows already marked when the panel appears (offscreen review renders).
    var initialSelection: [HistoryStripCard] = []
    /// Test seam: receives the panel's key monitor when the panel appears.
    var onKeyMonitorReady: ((HistoryHoverKeyMonitor) -> Void)? = nil

    private var hoveredCard: HistoryStripCard? {
        get { keyMonitor.hoveredCard }
        nonmutating set {
            if keyMonitor.hoveredCard != newValue { keyMonitor.hoveredCard = newValue }
        }
    }
    @State private var hoveredSource: HistoryStripMode?
    @State private var resultsViewport: CGRect = .zero
    @StateObject private var keyMonitor = HistoryHoverKeyMonitor()
    @StateObject private var selection = HistoryPasteSelection()

    /// Footer. Without marks it teaches the gestures; with marks it says what
    /// a click and Enter will do with them. `escapeClears` is false where no
    /// key monitor runs (Toolbox): there ⌘-click unmarks. Each hint is one
    /// plain-text block; the view separates them with hairlines.
    // WHY: .project-docs/decisions/2026-11-22-history-hint-keycaps.md
    static func hints(targetAppName: String?, selectedCount: Int = 0, escapeClears: Bool = true) -> [HistoryHint] {
        let target = (targetAppName?.isEmpty == false) ? targetAppName : nil
        guard selectedCount > 0 else {
            var hints = [HistoryHint(text: "Click to copy"), HistoryHint(text: "⌘-click for several")]
            if let target { hints.append(HistoryHint(text: "Enter to paste to", target: target)) }
            return hints
        }
        var hints = [HistoryHint(text: "Click to copy \(selectedCount)")]
        if let target {
            hints.append(HistoryHint(text: "Enter to paste \(selectedCount) to", target: target))
        }
        hints.append(HistoryHint(text: escapeClears ? "Esc to clear" : "⌘-click to unmark"))
        return hints
    }

    /// Enter pastes only where a target was captured; marks and copy work everywhere.
    static func canPaste(allowsKeyboardPaste: Bool, targetAppName: String?) -> Bool {
        allowsKeyboardPaste && !(targetAppName ?? "").isEmpty
    }

    /// What a plain click copies: every marked row in mark order when there
    /// are marks (the clicked row need not be one of them), else the row.
    // WHY: .project-docs/decisions/2026-11-22-history-multi-copy.md
    static func cardsToCopy(clicked: HistoryStripCard, marked: [HistoryStripCard]) -> [HistoryStripCard] {
        marked.isEmpty ? [clicked] : marked
    }

    private var canPaste: Bool {
        Self.canPaste(allowsKeyboardPaste: allowsKeyboardPaste, targetAppName: targetAppName)
    }

    private var contents: some View {
        VStack(spacing: Self.rowSpacing) {
            if edge {
                HStack(spacing: 8) {
                    IslandHoverBackButton(destination: HoverTool.clipboard.rawValue) { onEdgeBack?() }
                    modeRow
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("History")
            } else {
                modeRow
            }
            if let pendingRowCount {
                Text("Loading…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IslandInk.color.opacity(0.65))
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.viewportHeight(forCardCount: pendingRowCount))
            } else if cards.isEmpty {
                emptyStateRow
            } else {
                results.id(mode)
            }
            if !cards.isEmpty || !selection.isEmpty { hintRow }
        }
        .padding(.horizontal, Self.edgeInset)
        .padding(.top, edge ? Self.edgeInset : Self.topPadding)
        .padding(.bottom, edge ? Self.edgeInset : 0)
    }

    var body: some View {
        Group {
            if edge {
                let height = Self.edgeHeight(count: pendingRowCount ?? cards.count, selected: !selection.isEmpty,
                                             canPaste: canPaste)
                contents
                    .frame(height: height, alignment: .top)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .preference(key: EdgeContentHeight.self, value: .init(mode: .history, height: height))
            } else {
                contents.animation(.easeOut(duration: 0.14), value: cards.count)
            }
        }
        .onAppear {
            keyMonitor.onSelectMode = { [binding = $mode, onSelectMode] next in
                binding.wrappedValue = next
                onSelectMode(next)
            }
            keyMonitor.onPaste = onPaste
            keyMonitor.selectedCards = { [selection] in selection.cards }
            keyMonitor.onClearSelection = { [selection] in selection.clear() }
            initialSelection.forEach(selection.toggle)
            if allowsKeyboardPaste { keyMonitor.start() }
            onKeyMonitorReady?(keyMonitor)
        }
        .onDisappear {
            keyMonitor.stop()
            selection.clear()
        }
        .onChange(of: cards, initial: true) { _, cards in
            keyMonitor.update(mode: mode, cards: cards)
        }
        .onChange(of: mode) { _, mode in
            keyMonitor.update(mode: mode, cards: cards)
        }
        // The island captures the paste target in the same panelMode change
        // that shows this panel, so the name can arrive after onAppear. A
        // copy taken only at appear left Enter with marks passing the key on
        // (AppKit beeped) while the footer already offered the paste.
        // WHY: .project-docs/decisions/2026-11-22-history-multi-paste.md
        .onChange(of: targetAppName, initial: true) { _, name in
            keyMonitor.canPaste = Self.canPaste(allowsKeyboardPaste: allowsKeyboardPaste,
                                                targetAppName: name)
        }
    }

    /// The header owns horizontal arrows whenever no row is active, including
    /// the first key after opening History with its shortcut.
    private var headerActive: Bool { allowsKeyboardPaste && keyMonitor.activeCard == nil }

    private var modeRow: some View {
        VStack(spacing: 2) {
            if allowsKeyboardPaste {
                sourceTabs
                    .frame(height: 24)
                    .mask {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .padding(.horizontal, 3)
                    }
                HistoryNavigationHints(headerActive: headerActive, hasRows: cards.first?.source == mode,
                                       canPaste: keyMonitor.canPaste, hasMarks: !selection.isEmpty,
                                       pressed: keyMonitor.pressedKey)
            } else {
                sourceTabs
            }
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active = phase {
                hoveredCard = nil
                keyMonitor.followPointer(at: NSEvent.mouseLocation)
            }
        }
    }

    private var sourceTabs: some View {
        HStack(spacing: 0) {
            ForEach(Self.modeOrder, id: \.self) { candidate in
                Button {
                    guard mode != candidate else { return }
                    if let hoveredCard { onPreviewAnchorChange(hoveredCard, nil) }
                    hoveredCard = nil
                    keyMonitor.hoveredCard = nil
                    mode = candidate
                    onSelectMode(candidate)
                } label: {
                    Text(title(for: candidate))
                        .font(.system(size: edge ? 11 : 10, weight: .semibold))
                        .foregroundStyle(candidate == mode ? IslandInk.color : IslandInk.color.opacity(edge ? 0.72 : 0.58))
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(candidate == mode ? IslandInk.color.opacity(0.18) : Color.clear)
                        )
                        .onHover { inside in
                            if inside { hoveredSource = candidate }
                            else if hoveredSource == candidate { hoveredSource = nil }
                        }
                        .overlay {
                            if hoveredSource == candidate && keyMonitor.keyboardFocus == nil {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(IslandInk.color.opacity(0.10))
                                    .allowsHitTesting(false)
                            }
                            if candidate == mode && headerActive {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(IslandInk.color.opacity(0.7), lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                        }
                        // Whole tab tappable, not just the text glyphs. With
                        // .buttonStyle(.plain) the hit area is the label's
                        // content shape, which for a Text is the glyphs only —
                        // so clicks on the padded/background area missed and
                        // only the text switched tabs. Matches the sidebar's
                        // filterButton (HistoryStripSidebarView).
                        .contentShape(Rectangle())
                }
                .modifier(EdgeButton(radius: 8))
                .accessibilityLabel(title(for: candidate))
                .accessibilityAddTraits(candidate == mode ? .isSelected : [])
            }
        }
        .padding(.horizontal, edge ? 3 : 9)
        .frame(height: Self.rowHeight)
        .background {
            if edge {
                RoundedRectangle(cornerRadius: 10).fill(IslandInk.plate(0.22))
            } else {
                rowBackground(isHovered: false)
            }
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // Deliberately NOT lazy: the feed is capped to a few dozen
                // rows, and an eager stack gives the scroll view its full
                // content size on the first layout pass — a lazy stack
                // mid-grow underestimates it and the offset drifts.
                VStack(spacing: Self.rowSpacing) {
                    ForEach(cards) { card in
                        HistoryHoverRow(
                            card: card,
                            isHovered: keyMonitor.activeCard == card,
                            viewport: resultsViewport,
                            selectionPosition: selection.position(of: card),
                            onCopy: {
                                if NSEvent.modifierFlags.contains(.command) {
                                    selection.toggle(card)
                                } else {
                                    // A plain click with marks copies them all,
                                    // then the marks are done.
                                    onCopy(Self.cardsToCopy(clicked: card, marked: selection.cards))
                                    selection.clear()
                                }
                            },
                            onAnchorChange: { frame in
                                if let frame,
                                   let visible = HistoryRowGeometry(row: frame, viewport: resultsViewport).visible,
                                   HistoryHoverPreviewPolicy.needsPreview(
                                       for: card,
                                       availableTextWidth: HistoryHoverRow.textWidth(in: frame.width,
                                           edge: edge, selected: selection.position(of: card) != nil),
                                       edge: edge
                                   ) {
                                    onPreviewAnchorChange(card, visible)
                                } else {
                                    onPreviewAnchorChange(card, nil)
                                }
                            },
                            onHover: { hovering in
                                if hovering, card.source == mode {
                                    keyMonitor.followPointer(at: NSEvent.mouseLocation)
                                    hoveredCard = card
                                } else if hoveredCard == card {
                                    hoveredCard = nil
                                }
                            }
                        )
                        .overlay {
                            if keyMonitor.keyboardFocus == .row(card) {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(IslandInk.color.opacity(0.7), lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .id(card.id)
                        .overlay(alignment: .leading) {
                            if case .drop(let drop) = card, savedDropID == drop.id {
                                Capsule().fill(HistoryHoverVisualStyle.selectionColor)
                                    .frame(width: 3, height: 16).padding(.leading, 3)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .frame(height: Self.viewportHeight(forCardCount: cards.count))
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.hoverZoneSpaceName))
            } action: { resultsViewport = $0 }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.top)
            .onChange(of: keyMonitor.keyboardFocus) { _, focus in
                if case .row(let card) = focus { proxy.scrollTo(card.id) }
            }
            // The drawer grows 137→275 with a spring while this view is
            // born inside it (plus a scale transition) — the scroll view
            // inherits a clamped offset from the transient smaller viewport
            // and the top (most relevant) row ends up clipped. Re-pin to
            // the top after the spring settles (response 0.24s).
            .onAppear {
                guard !edge, let firstID = cards.first?.id else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard keyMonitor.keyboardFocus == nil else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(firstID, anchor: .top)
                    }
                }
            }
        }
    }

    private var emptyStateRow: some View {
        Text(emptyStateText)
            .font(.system(size: edge ? 12 : 10.5, weight: .medium))
            .foregroundStyle(IslandInk.color.opacity(edge ? 0.72 : 0.45))
            .frame(maxWidth: .infinity)
            .frame(height: Self.rowHeight)
            .background { if !edge { rowBackground(isHovered: false) } }
    }

    private var emptyStateText: String {
        switch mode {
        case .agent: return "No agent answers yet"
        case .drop: return savedDropID == nil ? "No drops yet" : "This dictation is unavailable"
        case .clipboard: return "Clipboard history is empty"
        }
    }

    @ViewBuilder
    private var hintRow: some View {
        if edge {
            let count = selection.count
            VStack(spacing: 3) {
                HStack(spacing: 8) {
                    Text(count == 0 ? "Click to copy" : "Click to copy \(count)")
                    IslandInk.color.opacity(0.24).frame(width: 1, height: 10)
                    Text(count == 0 ? "⌘-click to select" : allowsKeyboardPaste ? "Esc to clear" : "⌘-click to unmark")
                }
                if canPaste, let targetAppName {
                    Text("Return to paste in \(targetAppName)")
                        .truncationMode(.tail)
                        .help(targetAppName)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(IslandInk.color.opacity(0.74))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: canPaste ? Self.edgeHintHeight : Self.hintHeight)
        } else {
            standardHintRow
        }
    }

    private var standardHintRow: some View {
        HistoryHintBar(hints: Self.hints(
            targetAppName: targetAppName,
            selectedCount: selection.count,
            escapeClears: allowsKeyboardPaste
        ))
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: Self.hintHeight)
            .background {
                if IslandHoverGlass.usesNativeLiquidGlass {
                    historyForegroundLens(cornerRadius: 10, isHovered: false)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(IslandInk.plate(HistoryHoverVisualStyle.hintOpacity))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(IslandInk.color.opacity(0.08), lineWidth: 0.5)
                        )
                }
            }
    }

    private func title(for mode: HistoryStripMode) -> String {
        switch mode {
        case .agent: return "Agent"
        case .drop: return "Drop"
        case .clipboard: return "Clipboard"
        }
    }
}

/// One footer hint in plain text.
struct HistoryHint: Equatable {
    /// The hint up to the app name ("Click to copy", "Enter to paste 3 to").
    let text: String
    /// App the paste goes to. Drawn after the text and the only part that
    /// shortens when the footer is narrow, so the hints stay whole.
    var target: String? = nil

    var fullText: String { [text, target].compactMap { $0 }.joined(separator: " ") }
}

/// The footer's hints as separate plain-text blocks with a hairline between
/// them. The whole row steps down from 9.5 pt to 8 pt (as the old one-line
/// footer scaled to fit); only when 8 pt is still too wide does the app
/// name, and nothing else, shorten.
private struct HistoryHintBar: View {
    let hints: [HistoryHint]

    static let fontSizes: [CGFloat] = [9.5, 9, 8.5, 8]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Self.fontSizes, id: \.self) { size in
                row(size: size, truncatesTarget: false)
            }
            row(size: Self.fontSizes.last ?? 8, truncatesTarget: true)
        }
    }

    private func row(size: CGFloat, truncatesTarget: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(hints.enumerated()), id: \.offset) { index, hint in
                if index > 0 {
                    Capsule()
                        .fill(IslandInk.color.opacity(0.22))
                        .frame(width: 1, height: 10)
                }
                block(hint, truncatesTarget: truncatesTarget)
            }
        }
        .font(.system(size: size, weight: .medium))
        .foregroundStyle(IslandInk.color.opacity(0.55))
        .lineLimit(1)
    }

    @ViewBuilder
    private func block(_ hint: HistoryHint, truncatesTarget: Bool) -> some View {
        HStack(spacing: 3) {
            Text(hint.text)
                .fixedSize()
            if let target = hint.target {
                if truncatesTarget {
                    Text(target)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                } else {
                    Text(target).fixedSize()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hint.fullText)
    }
}

/// The eager stack keeps rows alive outside the scroll view. A row can
/// receive pointer events there even though its pixels have been clipped.
struct HistoryRowGeometry {
    let row: CGRect
    let viewport: CGRect

    var visible: CGRect? {
        let rect = row.intersection(viewport)
        return rect.isEmpty ? nil : rect
    }

    func contains(localPoint: CGPoint) -> Bool {
        visible?.contains(CGPoint(x: row.minX + localPoint.x, y: row.minY + localPoint.y)) == true
    }
}

private struct HistoryHoverRow: View {
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let card: HistoryStripCard
    let isHovered: Bool
    let viewport: CGRect
    /// 1-based paste order when the row is marked with ⌘-click.
    let selectionPosition: Int?
    let onCopy: () -> Void
    /// Follow the active row through keyboard scrolling and mouse hover.
    let onAnchorChange: (CGRect?) -> Void
    let onHover: (Bool) -> Void

    private var geometry: HistoryRowGeometry { .init(row: rowFrame, viewport: viewport) }

    @State private var rowFrame: CGRect = .zero

    static func textWidth(in width: CGFloat, edge: Bool, selected: Bool) -> CGFloat {
        guard edge else { return width - 24 }
        // Inner margins, the time/selection column, and the gap before it.
        return width - 20 - (selected ? 18 : 54) - 8
    }

    private var label: some View {
        HStack(spacing: 8) {
            if edge, case .clipboard(let item) = card {
                switch item.payload {
                case .image(let payload):
                    EdgeHistoryThumbnail(payload: payload)
                case .fileURLs:
                    Image(systemName: "doc")
                        .font(.system(size: 13))
                        .foregroundStyle(IslandInk.color.opacity(0.72))
                        .accessibilityHidden(true)
                case .text: EmptyView()
                }
            }
            Text(HistoryHoverContent.rowText(for: card))
                .font(.system(size: edge ? 12 : 10.5, weight: edge ? .medium : .semibold))
                .foregroundStyle(IslandInk.color.opacity(0.84))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let selectionPosition {
                HistorySelectionBadge(position: selectionPosition)
            } else if edge {
                Text(card.createdAt, style: .time)
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(IslandInk.color.opacity(0.64))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(width: 54, alignment: .trailing)
            }
        }
        .padding(.leading, edge ? 10 : 12)
        .padding(.trailing, edge ? 10 : selectionPosition == nil ? 12 : 8)
        .frame(height: HistoryHoverView.rowHeight)
        .background {
            if edge && selectionPosition == nil {
                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06))
            } else {
                rowBackground(isHovered: isHovered, isSelected: selectionPosition != nil)
            }
        }
        .contentShape(Rectangle())
    }

    var body: some View {
        Group {
            if edge {
                Button(action: onCopy) { label }
                    .modifier(EdgeButton(radius: 8))
                    .accessibilityHint("Click to copy. Command-click to mark several items.")
            } else {
                label.onTapGesture(perform: onCopy)
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(HistoryHoverView.hoverZoneSpaceName))
        } action: { frame in
            rowFrame = frame
            if edge && isHovered { onAnchorChange(frame) }
        }
        .onDisappear {
            if edge && isHovered {
                onHover(false)
                onAnchorChange(nil)
            }
        }
        .onHover { hovering in
            if hovering {
                guard geometry.visible != nil else { return }
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .animation(edge && reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .animation(edge && reduceMotion ? nil : .easeOut(duration: 0.12), value: selectionPosition)
        .accessibilityAddTraits(selectionPosition == nil ? [] : .isSelected)
        .onChange(of: isHovered ? geometry.visible : nil) { _, frame in
            onAnchorChange(frame)
        }
        .onChange(of: geometry.visible == nil) { _, hidden in
            if hidden { onHover(false) }
        }
        .onDisappear {
            if isHovered { onAnchorChange(nil) }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): onHover(geometry.contains(localPoint: point))
            case .ended: onHover(false)
            }
        }
        .allowsHitTesting(geometry.visible != nil)
    }
}

/// Uses the embedded 64 pt thumbnail only. Never open a full image just to list it.
private struct EdgeHistoryThumbnail: View {
    let payload: ClipboardImagePayload
    @State private var thumbnail: NSImage?

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 13))
                    .foregroundStyle(IslandInk.color.opacity(0.72))
            }
        }
        .frame(width: 34, height: 24)
        .clipShape(outline)
        .overlay(outline.strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: payload.uuid) {
            thumbnail = NSImage(data: payload.thumbnailData)
        }
    }
}

/// Paste order of a marked row: a small blue disk with its number.
private struct HistorySelectionBadge: View {
    let position: Int

    var body: some View {
        Text("\(position)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            // The system's text colour on a selected (accent) fill.
            .foregroundStyle(Color(nsColor: .alternateSelectedControlTextColor))
            .frame(minWidth: 18, minHeight: 18)
            .padding(.horizontal, position > 9 ? 3 : 0)
            .background(Capsule().fill(HistoryHoverVisualStyle.selectionColor))
            .accessibilityLabel("Paste \(position)")
    }
}

@ViewBuilder
private func rowBackground(isHovered: Bool, isSelected: Bool = false) -> some View {
    if isSelected {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        shape
            .fill(HistoryHoverVisualStyle.selectionColor.opacity(isHovered ? 0.34 : 0.26))
            .overlay(shape.strokeBorder(HistoryHoverVisualStyle.selectionColor.opacity(0.75), lineWidth: 1))
            .allowsHitTesting(false)
    } else if IslandHoverGlass.usesNativeLiquidGlass {
        historyForegroundLens(cornerRadius: 11, isHovered: isHovered)
    } else {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(IslandInk.plate(
                isHovered
                    ? HistoryHoverVisualStyle.rowHoverOpacity
                    : HistoryHoverVisualStyle.rowIdleOpacity
            ))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(IslandInk.color.opacity(isHovered ? 0.22 : 0.12), lineWidth: 0.5)
            )
    }
}

/// The drawer owns one native optical backdrop. Rows remain translucent
/// foreground lenses so they neither cover it nor stack another glass effect.
private func historyForegroundLens(cornerRadius: CGFloat, isHovered: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    return shape
        .fill(IslandInk.color.opacity(isHovered ? 0.16 : 0.06))
        .overlay {
            IslandHoverGlassRim(shape: shape, highlighted: isHovered)
        }
        .allowsHitTesting(false)
}
