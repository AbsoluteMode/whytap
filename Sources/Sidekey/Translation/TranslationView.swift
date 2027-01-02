import AppKit
import SwiftUI

struct TranslationView: View {
    @ObservedObject var text: TextTranslationModel
    @ObservedObject var subtitles: LiveSubtitleModel
    @ObservedObject var presentation: TranslationWindowController.Presentation
    let openSettings: (AIFeature) -> Void
    var embedded = false
    /// Closes the floating window; the embedded Toolbox pane has no close control.
    var close: () -> Void = {}
    /// The floating panel's click dispatch. The Toolbox pane watches
    /// the copy target through a local event monitor.
    @ObservedObject var hitTargets = SubtitleOverlayHitTargets()
    /// Copies the text translation and says "Copied ✓" for a moment; the
    /// controller owns it, so the floating window and the Toolbox pane keep it.
    @ObservedObject var copier = TranslationView.makeCopier()
    /// The overlay caption's scroll position; the controller owns it, so the
    /// panel can hand it scroll events.
    @ObservedObject var scroll = SubtitleCaptionScroll()
    var fitPalette: (CGFloat) -> Void = { _ in }
    @State private var measurements = TranslationPaletteLayout()
    private var palette: TranslationPaletteLayout {
        var layout = measurements
        layout.detachedTargets = edge && showsTargetChips
        return layout
    }
    @State private var closeHovered = false
    @FocusState private var inputFocused: Bool
    @FocusState private var resultFocused: Bool
    /// The result took focus from the keyboard (Tab), not from the click that copies it.
    @State private var resultFocusedByKeyboard = false
    @State private var inputHovered = false
    @State private var resultHovered = false
    /// The running overlay's controls: shown on hover and kept for
    /// `controlsLinger` after the pointer leaves, so a press that briefly
    /// loses hover (the panel turning key, a tooltip) still lands on Stop or ×.
    // WHY: .project-docs/decisions/2026-11-23-subtitle-pairs-close-speed.md
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var controlsShown = false
    @State private var hideControls: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isText: Bool { presentation.mode == .text }
    private var edge: Bool { !embedded }
    @FocusState private var closeFocused: Bool
    @State private var sessionHovered = false
    @FocusState private var sessionFocused: Bool

    var body: some View {
        Group {
            if !isText {
                subtitleContent
            } else if embedded {
                textContent(height: 0)
            } else {
                GeometryReader { proxy in
                    textContent(height: proxy.size.height)
                }
                .onChange(of: palette.idealHeight, initial: true) { _, height in fitPalette(height) }
            }
        }
        // Subtitles fit the panel's own minimum (360 pt); no wider floor here.
        .frame(minWidth: embedded || !isText ? 0 : 320, maxWidth: .infinity,
               minHeight: embedded || !isText ? 0 : 80, maxHeight: .infinity)
        .environment(\.islandEdgeStyle, edge)
        .onAppear { if isText && embedded { inputFocused = true } }
        .onChange(of: presentation.mode) { _, mode in if mode == .text && embedded { inputFocused = true } }
        // The Toolbox pane's window is Settings: its clicks on the text
        // translation reach the copy target through a local monitor.
        .onAppear { if embedded { hitTargets.startLocalCopyDispatch() } }
        .onDisappear { if embedded { hitTargets.stopLocalCopyDispatch() } }
    }

    /// The same backdrop as the ring’s other commands, including the opaque
    /// accessibility fallback. The editor and captions stay native above it.
    private var edgeGlass: some View {
        Color.clear
            .modifier(IslandHoverGlassSurfaceModifier(cornerRadius: EdgeTranslationLayout.rowRadius))
            .allowsHitTesting(false)
    }

    private var textRowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: edge ? EdgeTranslationLayout.rowRadius : 0, style: .continuous)
    }

    private func focusInput() {
        if embedded {
            inputFocused = true
        } else if let editor = presentation.inputEditor {
            editor.window?.makeFirstResponder(editor)
        }
    }

    // Leave room for both language names and even the longer Cancel action.
    private var pickerWidth: CGFloat { embedded ? 130 : 136 }

    private var sourcePicker: some View {
        MacPopup(items: [.init(value: "auto", label: "Auto-detect")] + languageItems,
                 selection: $subtitles.sourceCode, maxWidth: pickerWidth, appearance: .adaptive, showsFeedback: edge)
            .accessibilityLabel("Speech")
            .disabled(subtitles.phase.isRunning)
    }

    private var targetPicker: some View {
        MacPopup(items: languageItems, selection: $subtitles.targetCode, maxWidth: pickerWidth, appearance: .adaptive, showsFeedback: edge)
            .accessibilityLabel("Translate to")
            .disabled(subtitles.phase.isRunning)
    }

    private var languageItems: [MacPopup<String>.Item] {
        AppLanguage.all.sorted { $0.englishName < $1.englishName }.map {
            .init(value: $0.code, label: $0.displayName)
        }
    }

    private func textContent(height: CGFloat) -> some View {
        // WHY: docs/DESIGN.md — Quick Translate: two text rows.
        VStack(alignment: .leading, spacing: embedded ? 0 : palette.rowGap) {
            Group {
                if embedded {
                    TextField("", text: $text.input, prompt: Text(Self.inputPrompt))
                        .textFieldStyle(.plain)
                        .font(.system(size: 17))
                        .focused($inputFocused)
                        .onSubmit { text.translate() }
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            guard press.modifiers.contains(.command) else { return .ignored }
                            text.translate()
                            return .handled
                        }
                        .frame(minHeight: 24)
                } else {
                    TranslationTextInput(text: $text.input, presentation: presentation,
                                         submit: { text.translate() },
                                         measure: { height, line in
                                             measurements.inputHeight = height
                                             measurements.lineHeight = line
                                         })
                        .frame(height: palette.editorHeight(in: height))
                        .overlay(alignment: .leading) {
                            if text.input.isEmpty {
                                Text(Self.inputPrompt).font(.system(size: 20)).foregroundStyle(Color.white.opacity(0.74))
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                }
            }
                .padding(.horizontal, embedded ? 12 : 16)
                .padding(.vertical, embedded ? 12 : palette.inputInset)
                .contentShape(textRowShape)
                .onTapGesture { focusInput() }
                .background {
                    if edge { edgeGlass }
                    Color.white.opacity(inputHovered ? 0.10 : 0.065)
                }
                .clipShape(textRowShape)
                .onHover { inputHovered = $0 }
                .accessibilityLabel("Text to translate")
                .switchLayoutOnTyping()
                .accessibilityHint("Press Return to translate. Choose the target language below. Click the translation to copy it.")
            if palette.detachedTargets {
                targetChips.frame(height: EdgeTranslationLayout.targetHeight)
            } else {
                resultBand(height: height)
                    // Clip after the glass and interaction layers, including their shadows.
                    .background { if edge { edgeGlass } }
                    .clipShape(textRowShape)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy translation") { copyTranslation() }.disabled(!canCopyTranslation)
            Button("Clear") { text.input = ""; focusInput() }.disabled(text.input.isEmpty)
            if text.isTranslating { Button("Cancel translation") { text.cancel() } }
            Menu("Translate to") {
                ForEach(AppLanguage.all.sorted { $0.englishName < $1.englishName }, id: \.code) { language in
                    Button((text.target == .language(language.code) ? "✓ " : "") + language.displayName) {
                        text.choose(language.code)
                    }
                }
            }
            if !embedded {
                Button(subtitles.phase.isActive ? "Show active subtitles" : "Subtitles") { presentation.open(.subtitles) }
            }
        }
    }

    private func resultBand(height: CGFloat) -> some View {
        ScrollView {
            Group {
                if let issue = text.issue {
                    translationRecovery(issue)
                } else if showsTargetChips {
                    targetChips
                } else if canCopyTranslation {
                    // A click anywhere in the result block copies the whole
                    // translation; a drag still selects part of it (the
                    // click is only watched). Tint and target: the block below.
                    // WHY: .project-docs/decisions/2026-11-24-click-to-copy-translation.md
                    Text(textOutput)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusable(interactions: .activate)
                        .focused($resultFocused)
                        .onKeyPress(.return) {
                            copyTranslation()
                            return .handled
                        }
                        .accessibilityAction(named: "Copy translation", copyTranslation)
                } else {
                    Text(textOutput)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: text.issue != nil || inputTooLong ? (embedded ? 12 : 13) : (embedded ? 18 : 20),
                          weight: .medium))
            .foregroundStyle(text.result.isEmpty ? (edge ? Color.white.opacity(0.78) : Color.secondary) : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, embedded ? 12 : 16)
            .padding(.vertical, embedded ? 12 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !embedded { measurements.resultHeight = ceil(height) + 2 * palette.outputInset }
            }
        }
        .padding(.vertical, embedded ? 0 : palette.visibleOutputInset(in: height))
        .padding(.bottom, !embedded && canCopyTranslation ? palette.resultInset(in: height) : 0)
        .frame(maxWidth: .infinity, minHeight: edge ? EdgeTranslationLayout.targetHeight : 32,
               maxHeight: .infinity, alignment: .topLeading)
        // The whole result block is the copy target and lights up, not
        // just the text's lines (Maxim, 2026-11-25).
        // WHY: .project-docs/decisions/2026-11-24-click-to-copy-translation.md
        .contentShape(textRowShape)
        .background {
            let opacity = !canCopyTranslation ? 0 : (hitTargets.pressed == .copy ? 0.14 : (resultHovered ? 0.08 : 0))
            Rectangle().fill(.primary.opacity(opacity))
        }
        // Loading is a fill moving across the result band and back: it
        // promises no finish time, unlike a progress bar.
        // WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
        .background { if text.isTranslating && !reduceMotion { TranslationLoadingFill() } }
        .background(Color.black.opacity(0.08))
        .background {
            if canCopyTranslation {
                SubtitleOverlayHitReporter(control: .copy, targets: hitTargets, action: "copy",
                                           activate: copyTranslation)
            }
        }
        .onHover { resultHovered = $0 }
        .onDisappear { resultHovered = false }
        .onChange(of: resultFocused) { _, focused in
            resultFocusedByKeyboard = focused && Self.isKeyboardEvent(NSApp.currentEvent?.type)
        }
        .overlay {
            // The outline marks keyboard focus only: a click that copies the
            // translation must not draw a blue frame around it (the owner
            // asked to remove it, 2026-11-29).
            // WHY: .project-docs/decisions/2026-11-24-click-to-copy-translation.md
            if Self.showsResultFocusRing(focused: resultFocused, byKeyboard: resultFocusedByKeyboard,
                                         canCopy: canCopyTranslation) {
                if edge { Color.white.opacity(0.13).allowsHitTesting(false) }
                else { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false) }
            }
        }
        .help(canCopyTranslation ? "Click the translation or focus it and press Return to copy" : "")
        .overlay(alignment: .bottomTrailing) { if copier.copied { copiedBadge.padding(8) } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: copier.copied)
        .accessibilityLabel("Translation")
        .accessibilityValue(text.isTranslating ? "Translating" : "")
    }

    @FocusState private var settingsFocused: Bool

    private var inputTooLong: Bool {
        text.input.trimmingCharacters(in: .whitespacesAndNewlines).count > TextTranslationModel.inputLimit
    }

    private var textOutput: String {
        if inputTooLong {
            return "Keep each translation under 12,000 characters."
        }
        if let issue = text.issue { return issue.message }
        // With motion the moving fill says it; the words stay for Reduce Motion.
        if text.isTranslating { return reduceMotion ? "Translating…" : "" }
        return text.result
    }

    static let inputPrompt = "Type your text here"

    /// The focus outline of the result: only for focus that came from a key.
    static func showsResultFocusRing(focused: Bool, byKeyboard: Bool, canCopy: Bool) -> Bool {
        focused && byKeyboard && canCopy
    }

    static func isKeyboardEvent(_ type: NSEvent.EventType?) -> Bool {
        type == .keyDown || type == .keyUp
    }

    /// The idle result row offers the target languages instead of a placeholder.
    // WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
    static func showsTargetChips(result: String, hasIssue: Bool, isTranslating: Bool, inputTooLong: Bool) -> Bool {
        result.isEmpty && !hasIssue && !isTranslating && !inputTooLong
    }

    private var showsTargetChips: Bool {
        Self.showsTargetChips(result: text.result, hasIssue: text.issue != nil,
                              isTranslating: text.isTranslating, inputTooLong: inputTooLong)
    }

    /// Languages "+" can still add, by English name.
    static func addableLanguages(chips: [String]) -> [AppLanguage] {
        AppLanguage.all.filter { !chips.contains($0.code) }.sorted { $0.englishName < $1.englishName }
    }

    @State private var clippedChips: Edge.Set = []

    private var chipAnchor: UnitPoint {
        switch presentation.edge.side {
        case .right: return .trailing
        case .left: return .leading
        default: return .center
        }
    }

    private var targetChips: some View {
        let active = text.activeTarget.code
        let addable = Self.addableLanguages(chips: text.languages)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(text.languages, id: \.self) { code in
                        TranslationTargetChip(title: AppLanguage.find(code: code)?.englishName ?? code,
                                              selected: active == code, compact: embedded,
                                              select: { text.choose(code); focusInput() },
                                              remove: text.languages.count > 1
                                                  ? { text.removeLanguage(code); focusInput() } : nil)
                            .id(code)
                    }
                    if !addable.isEmpty {
                        TranslationAddLanguageButton(compact: embedded, languages: addable) { code in
                            text.choose(code)
                            focusInput()
                        }
                    }
                }
                .onGeometryChange(for: Edge.Set.self) { proxy in
                    guard edge, let visible = proxy.bounds(of: .scrollView) else { return [] }
                    var clipped: Edge.Set = []
                    if visible.minX > 1 { clipped.insert(.leading) }
                    if visible.maxX < proxy.size.width - 1 { clipped.insert(.trailing) }
                    return clipped
                } action: { clippedChips = $0 }
            }
            .defaultScrollAnchor(edge ? chipAnchor : nil)
            .mask {
                if edge && !clippedChips.isEmpty {
                    LinearGradient(stops: [
                        .init(color: clippedChips.contains(.leading) ? .clear : .black, location: 0),
                        .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.94),
                        .init(color: clippedChips.contains(.trailing) ? .clear : .black, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                } else { Color.black }
            }
            // The lit chip stays in view when the chips do not fit the row.
            .onChange(of: active) { _, code in proxy.scrollTo(code, anchor: .center) }
            .onAppear { proxy.scrollTo(active, anchor: .center) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Translate to")
    }

    private var canCopyTranslation: Bool {
        !text.result.isEmpty && !inputTooLong && !text.isTranslating && text.issue == nil
    }

    private func translationRecovery(_ issue: TranslationIssue) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(issue.message).fontWeight(.semibold)
            if let preview = issue.failure?.preview {
                Text("Incomplete result").font(.caption)
                Text(preview).textSelection(.enabled)
            }
            if !text.result.isEmpty {
                Text("Last completed translation").font(.caption)
                Text(text.result).textSelection(.enabled)
            }
            HStack {
                Button("Copy original") { copier.copy(text.input) }
                if let feature = issue.feature {
                    Button(issue.failure?.setupAction ?? "Settings") {
                        if issue.failure?.kind == .billing,
                           let account = AIRoutingStore.shared.route(for: feature)?.account,
                           let url = OnboardingKeyProvider.of(account.kind)?.billingURL {
                            NSWorkspace.shared.open(url)
                        } else { openSettings(feature) }
                    }.focused($settingsFocused)
                }
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let delay = max(0, Int(ceil((issue.failure?.retryAt ?? .distantPast).timeIntervalSince(tick.date))))
                    Button(delay > 0 ? "Retry in \(delay)s" : "Retry") { text.translate() }
                        .disabled(delay > 0 || !text.canTranslate)
                }
            }.buttonStyle(.bordered).controlSize(.small)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyTranslation() {
        guard canCopyTranslation else { return }
        copier.copy(text.result)
    }

    /// How long "Copied ✓" shows after a translation is copied.
    static let copiedShownFor: Duration = .seconds(1)

    /// Writes to `pasteboard` and tells VoiceOver, which does not see the badge.
    static func makeCopier(pasteboard: NSPasteboard = .general) -> PromptCopier {
        PromptCopier(copy: { value in
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                 userInfo: [.announcement: "Copied",
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }, shownFor: copiedShownFor)
    }

    private var copiedBadge: some View {
        HStack(spacing: 4) {
            Text("Copied")
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.black.opacity(0.72)))
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // WHY: .project-docs/decisions/2026-11-21-compact-subtitle-overlay.md
    // The original RealtimeTranslator overlay: a bottom-anchored dark caption
    // box of at most five lines. Only the language pair and Start/Stop were added.
    // Its content is phrase pairs, original beside translation.
    // WHY: .project-docs/decisions/2026-11-21-subtitle-phrase-pairs.md
    @ViewBuilder private var subtitleContent: some View {
        let rows = SubtitleCaption.rows(lines: subtitles.lines, live: subtitles.live,
                                        liveTranslation: subtitles.liveTranslation, liveID: subtitles.liveID,
                                        limit: embedded ? SubtitleCaption.maxPairs
                                            : scroll.isFollowing
                                                ? SubtitleCaptionScroll.followedLimit(height: scroll.viewportHeight,
                                                                                      minimum: Self.followedPairs)
                                                : SubtitleCaption.historyPairs)
        if embedded {
            VStack(alignment: .leading, spacing: 8) {
                subtitleControls
                if let issue = subtitles.issue {
                    errorCard(issue)
                }
                if !rows.isEmpty || subtitles.issue == nil && SubtitleCaption.status(hasRows: false, phase: subtitles.phase, issue: nil) != nil {
                    caption(rows)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                        .contextMenu { subtitleMenu }
                }
                if waitingWithoutAudio { audioPermissionsButton }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            // The box fills the panel the user moved and sized
            // (`SubtitleOverlayFrame`), so its size depends only on the panel,
            // never on what it shows: controls never move and no text reflows.
            // WHY: .project-docs/decisions/2026-11-25-subtitle-overlay-move-resize-scroll.md
            // WHY: .project-docs/decisions/2026-11-23-subtitle-steady-overlay.md
            VStack(alignment: .leading, spacing: 6) {
                if !subtitles.phase.isRunning { subtitleControls }
                if let issue = subtitles.issue, !rows.isEmpty {
                    Text(issue.message + " Speech during the gap isn’t recorded.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                }
                overlayCaption(rows)
                    .padding(.trailing, presentation.subtitleReturnInside && !rows.isEmpty && subtitles.issue == nil
                             ? SubtitleReturnLayout.rail : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .layoutPriority(-1)
                if let feature = subtitles.issue?.feature {
                    // The panel is never key: the window dispatches the
                    // first click (`SubtitleOverlayHitTargets`), as for Stop.
                    Button(subtitles.issue?.message.contains("Keys & models") == true
                           ? "Open Settings" : "Open Keys & models") { openSettings(feature) }.controlSize(.small)
                        .background(SubtitleOverlayHitReporter(control: .fix, targets: hitTargets,
                                                               action: "fix-\(feature.rawValue)",
                                                               activate: { openSettings(feature) }))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { edgeGlass }
            // While running, the controls cover the top of the caption on
            // hover instead of pushing it: Stop and × stay in one place.
            .overlay(alignment: .top) {
                // A pointer leaving must not remove a keyboard or VoiceOver
                // user's active control. Showing the panel still leaves focus alone.
                if subtitles.phase.isRunning && (controlsShown || presentation.subtitleWindowKey || voiceOverEnabled) {
                    subtitleControls
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(white: 0.105).opacity(0.98),
                                    in: UnevenRoundedRectangle(topLeadingRadius: 16,
                                                               topTrailingRadius: 16))
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if presentation.subtitleReturnInside && !scroll.isFollowing && !rows.isEmpty && subtitles.issue == nil {
                    SubtitleReturnArrow(scroll: scroll, targets: hitTargets, inside: true)
                        .padding([.trailing, .bottom], SubtitleReturnLayout.inset - SubtitleOverlayFrame.margin)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onHover(perform: overlayHover)
            .accessibilityElement(children: .contain)
            .accessibilityActions {
                if !scroll.isFollowing && !rows.isEmpty && subtitles.issue == nil {
                    Button("Show latest subtitles") { scroll.follow() }
                }
                // Assistive clients can also stop the session from the
                // caption without first moving the pointer over the box.
                let action = subtitles.sessionAction
                if subtitles.phase.isRunning {
                    Button(subtitles.phase == .connecting ? "Cancel subtitles" : "Stop subtitles") {
                        subtitles.perform(action)
                    }
                    Button("Close subtitles", action: close)
                }
            }
            .contextMenu { subtitleMenu }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: controlsShown)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: subtitles.phase)
            .overlay {
                SubtitleResizeOverlay(hint: hitTargets.resizeHint)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(SubtitleOverlayFrame.margin)
            // The margin around the box is the edge a press resizes; fully
            // clear pixels would let that press through to the app below.
            .background(Color.black.opacity(Self.marginOpacity))
            .onChange(of: subtitles.phase) { _, phase in if phase == .connecting { scroll.reset() } }
            .onChange(of: subtitles.issue != nil) { _, failed in if failed { scroll.reset() } }
            .onChange(of: subtitles.lines.isEmpty) { _, empty in if empty { scroll.reset() } }
        }
    }

    /// Barely there: enough for the window server to give the margin's
    /// presses to the panel, invisible over any picture.
    static let marginOpacity = 0.012

    /// The overlay's caption area: a status, the hint before the first
    /// session, or the pairs with their scroll position.
    @ViewBuilder private func overlayCaption(_ rows: [SubtitleCaption.Row]) -> some View {
        if let status = SubtitleCaption.status(hasRows: !rows.isEmpty, phase: subtitles.phase, issue: rows.isEmpty ? subtitles.issue : nil) {
            captionText(edge ? status.replacingOccurrences(of: "Keys & models", with: "Keys\u{a0}&\u{a0}models") : status,
                        compact: subtitles.issue != nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: subtitles.issue == nil ? .bottomLeading : .topLeading)
                // Inside the caption, so the box keeps its size when audio starts.
                .overlay(alignment: .bottomTrailing) {
                    if waitingWithoutAudio {
                        audioPermissionsButton
                            .background(SubtitleOverlayHitReporter(control: .audio, targets: hitTargets, action: "audio",
                                                                   activate: { Self.openAudioPermissions() }))
                    }
                }
                .clipped()
        } else if rows.isEmpty {
            Text(Self.idleHint)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(Self.idleHintOpacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge ? .leading : .bottomLeading)
        } else {
            caption(rows)
                // The size a scroll works with is the caption's on screen,
                // not a measurement pass's (`SubtitleCaptionGeometry`).
                .onGeometryChange(for: CGSize.self) { $0.size } action: { [scroll] size in scroll.setViewport(size) }
        }
    }

    /// Before the first session the box explains its one action.
    static let idleHint = "Start translates what this Mac plays."
    /// Dim, but at least 4.5:1 against the box over a bright picture.
    static let idleHintOpacity = 0.68

    /// How long the running overlay keeps its controls after hover ends.
    static let controlsLinger: Duration = .seconds(1)

    private func overlayHover(_ hovering: Bool) {
        hideControls?.cancel()
        guard !hovering else { controlsShown = true; return }
        hideControls = Task { @MainActor in
            try? await Task.sleep(for: Self.controlsLinger)
            guard !Task.isCancelled else { return }
            controlsShown = false
        }
    }

    /// The running caption of the default 190 pt panel: five lines of the
    /// 18 pt translation, as many as the original overlay showed. A resized
    /// panel's caption takes the box's whole inner area instead.
    static let captionHeight: CGFloat = 146
    /// The original's share of the width: Russian runs about a fifth longer
    /// than English and is the line being read.
    static let sourceFraction: CGFloat = 0.38

    /// The default overlay panel is 760 pt wide: 10 pt outside and 16 pt inside the box.
    static let overlayContentWidth: CGFloat = 760 - 2 * 10 - 2 * 16

    /// Pairs laid out while following: more than a tall box shows, so a
    /// scroll back starts with something above. Scrolled back, the whole
    /// history (`SubtitleCaption.historyPairs`).
    static let followedPairs = 24

    /// "Open audio permissions" only when the silence may be macOS
    /// withholding system audio, never while a granted Mac is just quiet.
    // WHY: .project-docs/decisions/2026-11-25-system-audio-heard-means-allowed.md
    private var waitingWithoutAudio: Bool {
        subtitles.phase == .listening && subtitles.silenceMayMeanNoAccess
            && subtitles.lines.isEmpty && subtitles.live.isEmpty
    }

    /// Pairs when there are phrases, otherwise one status line. In the
    /// overlay the caption has a fixed size: pairs are bottom-anchored with a
    /// fixed column split, the live pair settles in place, and older lines
    /// leave at the top as new ones push them up. Toolbox keeps whole pairs.
    @ViewBuilder private func caption(_ rows: [SubtitleCaption.Row]) -> some View {
        if let status = SubtitleCaption.status(hasRows: !rows.isEmpty, phase: subtitles.phase, issue: rows.isEmpty ? subtitles.issue : nil) {
            captionText(status, compact: subtitles.issue != nil)
        } else if embedded {
            NewestRowsLayout(spacing: 6, maxHeight: 150) {
                ForEach(rows) { row in
                    pairRow(row)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .clipped()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: rows)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Subtitles")
        } else {
            // Bottom-anchored, clipped at the top with a short fade: new text
            // pushes older lines up smoothly, a line at a time.
            let layout = SteadyPairsLayout(rowSpacing: edge ? 5 : 8, columnSpacing: edge ? 12 : 18, sourceFraction: Self.sourceFraction,
                                           size: CGSize(width: Self.overlayContentWidth, height: Self.captionHeight),
                                           inset: Self.bandInset, fills: true, anchor: scroll.anchor,
                                           geometry: scroll.geometry)
            layout {
                ForEach(rows) { row in
                    Group {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(.white.opacity(row.ordinal.isMultiple(of: 2) ? Self.bandOpacity : 0))
                            .layoutValue(key: SubtitleRowID.self, value: row.id)
                        sourceText(row).modifier(NewestLinesColumn())
                        translationText(row).modifier(NewestLinesColumn())
                    }
                    .transition(.opacity)
                }
            }
            .clipped()
            .mask {
                // Scrolled back, the bottom fades too: newer pairs wait below.
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .black, location: SteadyPairsLayout.topFade)]
                                   + (scroll.isFollowing ? [] : [.init(color: .black, location: 0.9),
                                                                 .init(color: .clear, location: 1)]),
                               startPoint: .top, endPoint: .bottom)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: rows)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Subtitles")
        }
    }

    /// Every other pair sits on a faint band, so where one chunk ends and the
    /// next begins is visible at a glance (chosen by the user from dots, an
    /// accent first letter and bands). The band follows the pair's position
    /// in the session, so it never jumps when an old pair leaves.
    // WHY: .project-docs/decisions/2026-11-21-subtitle-phrase-pairs.md
    static let bandOpacity = 0.07
    static let bandInset = CGSize(width: 8, height: 3)

    private func sourceText(_ row: SubtitleCaption.Row) -> some View {
        Text(row.source)
            .font(.system(size: embedded ? 12 : 15, weight: .regular, design: .rounded))
            .foregroundStyle(.white.opacity(edge ? (row.isLive ? 0.65 : 0.75) : (row.isLive ? 0.42 : 0.6)))
            .lineSpacing(2)
    }

    /// Toolbox pairs: the pane is too narrow for two columns, so the original
    /// sits above its translation.
    @ViewBuilder private func pairRow(_ row: SubtitleCaption.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !row.source.isEmpty { sourceText(row).frame(maxWidth: .infinity, alignment: .leading) }
            translationText(row).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Self.bandInset.width)
        .padding(.vertical, Self.bandInset.height)
        .background {
            if row.ordinal.isMultiple(of: 2) {
                RoundedRectangle(cornerRadius: 7).fill(.white.opacity(Self.bandOpacity))
            }
        }
    }

    @ViewBuilder private func translationText(_ row: SubtitleCaption.Row) -> some View {
        switch row.translation {
        case .text(let value):
            Text(value)
                .font(.system(size: embedded ? 14 : 18, weight: .medium, design: .rounded))
                .foregroundStyle(.white)
                .lineSpacing(2)
        case .live(let value):
            // Still being spoken by the speech translator.
            Text(value)
                .font(.system(size: embedded ? 14 : 18, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(edge ? 0.8 : 0.55))
                .lineSpacing(2)
        case .pending:
            Image(systemName: "ellipsis")
                .font(.system(size: embedded ? 12 : 15, weight: .semibold))
                .foregroundStyle(.white.opacity(edge ? 0.68 : 0.35))
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && !row.isLive)
                .accessibilityLabel(row.isLive ? "Listening" : "Translating")
        case .failed:
            Text("Not translated")
                .font(.system(size: embedded ? 11 : 13, weight: .regular, design: .rounded))
                .foregroundStyle(.white.opacity(edge ? 0.68 : 0.35))
        }
    }

    /// `compact`: a problem's message, smaller, so it and its fix fit the panel.
    private func captionText(_ value: String, compact: Bool = false) -> some View {
        // At most five lines; the box height hugs shorter text (its width spans
        // the panel, as in the original) and older words leave
        // at the top, so the newest line never moves.
        Text(value)
            .font(.system(size: embedded || compact ? 15 : 20, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .lineSpacing(3)
            .lineLimit(compact ? 3 : 5)
            .truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Subtitles")
            .accessibilityValue(value)
    }

    private var subtitleControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                languagePair
                if subtitles.issue != nil && !subtitles.lines.isEmpty {
                    Button("Copy", systemImage: "doc.on.doc") { copyCaptions() }.labelStyle(.iconOnly)
                        .help("Copy completed captions").buttonStyle(.bordered)
                        .background(SubtitleOverlayHitReporter(control: .copy, targets: hitTargets, action: "captions", activate: copyCaptions))
                }
                Spacer(minLength: edge ? 0 : 6)
                sessionButton
                if !embedded { closeButton }
            }
            VStack(alignment: .leading, spacing: 6) {
                languagePair
                HStack {
                    Spacer(minLength: 0)
                    sessionButton
                    if !embedded { closeButton }
                }
            }
        }
        .font(.system(size: 12))
        .environment(\.colorScheme, embedded ? colorScheme : .dark)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var languagePair: some View {
        HStack(spacing: 6) {
            sourcePicker
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            targetPicker
        }
        // A press on the menus is theirs; the rest of the row moves the overlay.
        .background { if !embedded { SubtitleOverlayHitReporter(control: .controls, targets: hitTargets,
                                                                 action: "languages", activate: {}) } }
    }

    /// The session button's click goes through the window (`hitTargets`)
    /// bound to the action drawn now (Start, Cancel or Stop, with its
    /// session), never to the phase at mouse-up: the model runs it only while
    /// it is still the action shown. A press whose action changes is dropped.
    private var sessionButton: some View {
        let action = subtitles.sessionAction
        let model = subtitles
        return sessionButtonBody(action)
            // The window takes the click, so the button shows the press itself.
            .opacity(hitTargets.pressed == .session ? 0.6 : 1)
            .background(SubtitleOverlayHitReporter(
                control: .session, targets: hitTargets,
                action: String(describing: action),
                activate: { model.perform(action) }))
    }

    @ViewBuilder private func sessionButtonBody(_ action: SubtitleSessionAction) -> some View {
        if edge {
            edgeSessionButton(action)
        } else {
            standardSessionButton(action)
        }
    }

    private func edgeSessionButton(_ action: SubtitleSessionAction) -> some View {
        let label: (title: String, symbol: String)
        switch action {
        case .start: label = subtitles.issue == nil ? ("Start", "play.fill") : ("Reconnect", "arrow.clockwise")
        case .stop: label = ("Stop", "stop.fill")
        case .cancel: label = ("Cancel", "xmark")
        }
        let pressed = hitTargets.pressed == .session
        return Button { subtitles.perform(action) } label: {
            HStack(spacing: 6) {
                Image(systemName: label.symbol).font(.system(size: 10, weight: .bold))
                Text(label.title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(.white.opacity(pressed ? 0.65 : sessionHovered ? 1 : 0.88), in: Capsule())
            .overlay { if sessionFocused { Capsule().strokeBorder(.black.opacity(0.55), lineWidth: 2) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { sessionHovered = $0 }
        .focused($sessionFocused)
        .focusEffectDisabled()
        .accessibilityLabel(label.title + " subtitles")
    }

    @ViewBuilder private func standardSessionButton(_ action: SubtitleSessionAction) -> some View {
        switch action {
        case .cancel:
            Button("Cancel") { subtitles.perform(action) }
                .accessibilityLabel("Cancel subtitles")
        case .stop:
            Button("Stop", systemImage: "stop.fill") { subtitles.perform(action) }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Stop subtitles")
        case .start:
            // After Stop the session shows as stopped at once; the last
            // translation still settles in the background.
            Button(subtitles.issue == nil ? "Start" : "Reconnect", systemImage: "play.fill") { subtitles.perform(action) }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(subtitles.issue == nil ? "Start subtitles" : "Reconnect subtitles")
        }
    }

    private var closeButton: some View {
        Button(action: close) {
            // A 28 pt target, Stop's height. No tooltip: its window could
            // take hover from the running overlay's controls mid-press.
            Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                // Hover and press show the whole 28 pt target.
                .background(Circle().fill(.white.opacity(hitTargets.pressed == .close ? 0.22 : closeFocused ? 0.18 : closeHovered ? 0.12 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(closeHovered ? .primary : .secondary)
        .onHover { closeHovered = $0 }
        .focused($closeFocused)
        .background(SubtitleOverlayHitReporter(control: .close, targets: hitTargets, action: "close", activate: close))
        .accessibilityLabel("Close subtitles")
    }

    /// System Settings → Privacy & Security → Screen & System Audio Recording.
    static func openAudioPermissions() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            openURL(url)
        }
    }

    /// Opens a System Settings pane (tests record instead).
    nonisolated(unsafe) static var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private var audioPermissionsButton: some View {
        Button("Open audio permissions") { Self.openAudioPermissions() }
        .buttonStyle(.link)
        .font(.caption)
    }

    private func copyCaptions() {
        let value = subtitles.lines.map { $0.translation ?? $0.source }.joined(separator: "\n\n")
        if !value.isEmpty { copier.copy(value) }
    }

    @ViewBuilder private var subtitleMenu: some View {
        Button("Copy translation") {
            let value = subtitles.lines.compactMap(\.translation).joined(separator: "\n\n")
            guard !value.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
        .disabled(!subtitles.lines.contains { $0.translation != nil })
        Button("Clear") { subtitles.clear() }
            .disabled(subtitles.phase.isActive || subtitles.lines.isEmpty)
        if !embedded {
            Button("Translate text") { presentation.open(.text) }
        }
    }

    private func errorCard(_ issue: TranslationIssue) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(issue.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let feature = issue.feature {
                Button("Keys & models") { openSettings(feature) }.controlSize(.small)
            }
        }.padding(12).background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// One target language under the Translate input: white when selected; the
/// small cross removes a language (the last one has none).
// WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
struct TranslationTargetChip: View {
    let title: String
    let selected: Bool
    var compact = false
    let select: () -> Void
    var remove: (() -> Void)?
    @State private var hovered = false
    @State private var removeHovered = false
    @Environment(\.islandEdgeStyle) private var edge
    @FocusState private var selectFocused: Bool
    @FocusState private var removeFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 2) {
            Button(action: select) {
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .lineLimit(1)
                    .padding(.leading, compact ? 9 : 11)
                    .padding(.trailing, remove == nil ? (compact ? 9 : 11) : 2)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($selectFocused)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: compact ? 7.5 : 8.5, weight: .bold))
                        .opacity(removeHovered || removeFocused ? 1 : 0.57)
                        .frame(width: compact ? 16 : 18)
                        .frame(maxHeight: .infinity)
                        .padding(.trailing, compact ? 4 : 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { removeHovered = $0 }
                .focused($removeFocused)
                .help("Remove \(title)")
                .accessibilityLabel("Remove \(title)")
            }
        }
        .frame(height: compact ? 24 : 28)
        // The floating palette is always dark; the Toolbox pane follows the
        // system, so the tints come from the text color, not from white.
        .foregroundStyle(selected ? (colorScheme == .dark ? Color.black : Color.white) : Color.primary)
        .background(selected ? Color.primary.opacity(edge && (hovered || selectFocused) ? 0.8 : 1)
                             : Color.primary.opacity(selectFocused ? 0.24 : hovered ? 0.18 : 0.10), in: Capsule(style: edge ? .circular : .continuous))
        .background { if edge { EdgeLanguageSurface() } }
        .overlay {
            if edge && selected {
                Capsule(style: .circular).strokeBorder(.black.opacity(0.32), lineWidth: 1).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
    }
}

/// A detached chip needs its own contrast over a light page or a video.
private struct EdgeLanguageSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        Capsule(style: .circular).fill(EdgeControlSurface.tint(opaque: opaque))
            .overlay { Capsule(style: .circular).strokeBorder(.white.opacity(0.20), lineWidth: 0.75) }
            .allowsHitTesting(false)
    }
}

/// The translation is loading: a light fill grows across the result band and
/// recedes, for as long as the request runs.
// WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
struct TranslationLoadingFill: View {
    /// One sweep there and back.
    static let period: TimeInterval = 1.8
    @State private var started = Date()

    /// The filled share of the band `elapsed` seconds in: 0 → 1 → 0, eased.
    static func fraction(elapsed: TimeInterval) -> Double {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        return 0.5 - 0.5 * cos(2 * .pi * elapsed / period)
    }

    var body: some View {
        TimelineView(.animation) { context in
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: proxy.size.width * Self.fraction(elapsed: context.date.timeIntervalSince(started)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// "+" after the chips: a circle of the chips' height that lights up under the
/// pointer, like a chip (the owner asked for a circle and a hover highlight,
/// 2026-11-29). It is a plain button, so its shape is ours: a SwiftUI `Menu`
/// with the borderless style drew only its glyph and ignored the frame. The
/// list opens under the button itself, so the keyboard and VoiceOver get it
/// where the button is, not where the pointer was left.
// WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
struct TranslationAddLanguageButton: View {
    var compact = false
    let languages: [AppLanguage]
    let choose: (String) -> Void
    @State private var hovered = false
    @Environment(\.islandEdgeStyle) private var edge
    @State private var anchor = TranslationMenuAnchor()
    @FocusState private var focused: Bool

    var body: some View {
        let side: CGFloat = compact ? 24 : 28
        Button {
            TranslationLanguageMenu.pop(languages, under: anchor.view, choose: choose)
            // Menu tracking swallows the pointer leaving: do not stay lit.
            hovered = false
        } label: {
            Image(systemName: "plus")
                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                .frame(width: side, height: side)
                .background(Color.primary.opacity(focused ? 0.26 : hovered ? 0.18 : 0.10), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // The row's placeholder tint is dimmer; "+" reads like the chips.
        .foregroundStyle(Color.primary)
        .background { if edge { EdgeLanguageSurface() } }
        .background(TranslationMenuAnchorView(anchor: anchor))
        .focused($focused)
        .onHover { hovered = $0 }
        .help("Add a language")
        .accessibilityLabel("Add a language")
        .accessibilityHint("Opens the list of languages")
    }
}

/// The AppKit view under "+", where its menu is placed.
@MainActor
final class TranslationMenuAnchor {
    weak var view: NSView?
}

private struct TranslationMenuAnchorView: NSViewRepresentable {
    let anchor: TranslationMenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// The list "+" opens: a native menu under the button, languages by English
/// name (as on the chips; the list is read by people who may not know a
/// language's own name).
@MainActor
enum TranslationLanguageMenu {
    private final class Target: NSObject {
        let choose: (String) -> Void
        init(_ choose: @escaping (String) -> Void) { self.choose = choose }
        @objc func pick(_ item: NSMenuItem) {
            if let code = item.representedObject as? String { choose(code) }
        }
    }

    static func menu(_ languages: [AppLanguage], target: AnyObject, action: Selector) -> NSMenu {
        let menu = NSMenu()
        for language in languages {
            let item = NSMenuItem(title: language.englishName, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = language.code
            menu.addItem(item)
        }
        return menu
    }

    /// Where the menu's top-left corner goes in `anchor`: just under it. A
    /// flipped view counts downwards.
    static func origin(in bounds: NSRect, flipped: Bool, gap: CGFloat = 4) -> NSPoint {
        NSPoint(x: bounds.minX, y: flipped ? bounds.maxY + gap : bounds.minY - gap)
    }

    static func pop(_ languages: [AppLanguage], under anchor: NSView?, choose: @escaping (String) -> Void) {
        guard !languages.isEmpty, let anchor, anchor.window != nil else { return }
        let target = Target(choose)
        let menu = menu(languages, target: target, action: #selector(Target.pick(_:)))
        // Tracking is synchronous; the target lives until the menu closes.
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: origin(in: anchor.bounds, flipped: anchor.isFlipped), in: anchor)
        }
    }
}
