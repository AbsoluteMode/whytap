import SwiftUI

/// The inner answer stack shared by every agent answer surface (today the
/// Dynamic Island `IslandAgentAnswerPanelView`). Carries the permission
/// card, Pill 1 / Pill 2, and the rendered block list (including the
/// useful_links selection chip). Holds NO chrome of its own — the host
/// owns the window frame, close button, and height measurement — so any
/// surface renders the body bit-for-bit identically.
@MainActor
struct AgentAnswerBodyView: View {
    @Environment(\.islandEdgeStyle) private var edge
    /// Max width the inner pills hug before truncating / wrapping. Pill 1
    /// caps the request at this width; the value tracks the
    /// historical response-panel content width (336pt) so the pills keep
    /// their established proportions regardless of the host's own frame.
    static let panelWidth: CGFloat = 336
    private static let pillSpacing: CGFloat = 6
    static let topPadding: CGFloat = 2
    private static let bottomPadding: CGFloat = 8

    @ObservedObject var store: AskResponseStore
    /// Selection state for the visible useful_links block, injected by the
    /// host so the rolling-hint chip and the hotkey controller share one
    /// source of truth.
    @ObservedObject var usefulLinksSelectionState: UsefulLinksSelectionState
    /// Max content width. The island answer card drives this from the island's
    /// `compactWidth` so the pills span the full Dynamic Island width — the old
    /// fixed 336pt left desktop showing at the sides on wide-notch MacBooks
    /// (compactWidth > 336). Defaults to the legacy 336 for any other host.
    var contentMaxWidth: CGFloat = AgentAnswerBodyView.panelWidth
    let contentMaxHeight: CGFloat
    /// Tells a stack of answers how much room this one asks for.
    var onExtent: (AnswerExtent) -> Void = { _ in }
    @State private var shotHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var stepsHeight: CGFloat = 0
    @State private var blocksHeight: CGFloat = 0
    @State private var textHeight: CGFloat = 0
    @State private var errorHeight: CGFloat = 0

    var body: some View {
        let blocks = displayBlocks
        if store.status == .failed, store.displayedPermission == nil,
           blocks.count == 1, case .stateError(let failure) = blocks.first {
            // The error owns its surface. A second Edge panel behind it leaves
            // two different corner radii and an extra strip below the message.
            StateErrorView(block: failure, maxHeight: contentMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { errorHeight = $0 }
                .onChange(of: errorHeight, initial: true) { onExtent(AnswerExtent(full: $1, brief: $1)) }
        } else {
            answerStack(blocks)
                .onChange(of: extent(hasBlocks: !blocks.isEmpty), initial: true) { onExtent($1) }
        }
    }

    private var showsText: Bool {
        store.displayedPermission == nil && store.status != .failed && !store.streamingText.isEmpty
    }

    private func extent(hasBlocks: Bool) -> AnswerExtent {
        AnswerExtent(header: hasHeader ? headerHeight : 0,
                     steps: store.displayedPermission == nil && !store.taskSteps.isEmpty ? stepsHeight : 0,
                     text: showsText ? textHeight + 2 * ToolLabelPill.verticalPadding : 0,
                     shot: shotHeight, blocks: hasBlocks ? blocksHeight : 0,
                     padding: Self.topPadding + Self.bottomPadding, spacing: Self.pillSpacing)
    }

    private func answerStack(_ blocks: [UIBlock]) -> some View {
        VStack(alignment: .leading, spacing: Self.pillSpacing) {
            if hasHeader {
                header
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            }
            if showsText {
                ToolLabelPill(
                    text: store.streamingText,
                    isCompleted: store.streamCompleted,
                    maxBodyHeight: maxAnswerHeight(hasBlocks: !blocks.isEmpty),
                    answerBodyHeight: $textHeight
                )
            }
            if store.displayedPermission == nil, store.streamCompleted, store.status != .failed,
               let id = store.answerTurnID, let workspace = AgentWorkspace.installed,
               workspace.preview(for: id) != nil {
                AgentShotCard(workspace: workspace, turn: id, width: contentMaxWidth,
                              maxHeight: min(220, max(AnswerExtent.briefShot,
                                                      contentMaxHeight * (blocks.isEmpty ? 0.46 : 0.36))))
                    .id(id)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shotHeight = $0 }
                    .onDisappear { shotHeight = 0 }
            }
            if store.displayedPermission == nil, !blocks.isEmpty {
                // A Shot and several actions can otherwise leave one pixel
                // of text in a shared slot. Keep the actions scrollable.
                if shotHeight > 0, contentMaxHeight < 380 {
                    ScrollView(.vertical) { renderedBlocks(blocks) }
                        .frame(height: floor(contentMaxHeight * AnswerExtent.sharedBlocks))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blocksHeight = $0 }
                } else {
                    renderedBlocks(blocks)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { blocksHeight = $0 }
                }
            }
        }
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.bottomPadding)
        .background {
            if edge && store.displayedPermission == nil {
                EdgePanelSurface()
            }
        }
    }

    private var hasHeader: Bool {
        store.displayedPermission != nil || shouldShowChatTitlePill || !store.taskSteps.isEmpty
    }

    // WHY: .project-docs/decisions/2026-11-21-structured-agent-answers.md
    private func maxAnswerHeight(hasBlocks: Bool) -> CGFloat {
        let headerSpace = hasHeader ? headerHeight + Self.pillSpacing : 0
        let blockSpace = hasBlocks ? blocksHeight + Self.pillSpacing : 0
        let shotSpace = shotHeight > 0 ? shotHeight + Self.pillSpacing : 0
        return max(1, contentMaxHeight - Self.topPadding - Self.bottomPadding - shotSpace
                   - headerSpace - blockSpace - 2 * ToolLabelPill.verticalPadding)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Self.pillSpacing) {
            // Permission prompt card: shown when Claude Code asks to use a
            // gated tool (Bash / network / MCP-write). Rendered at the top
            // of the stack so it is prominent. Allow/Deny resolve the
            // pending ask via AskResponseStore.decide(_:).
            if let p = store.displayedPermission, store.approvalFeedback?.showingCard != false {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: store.approvalFeedback == nil)) { _ in
                    PermissionPromptView(prompt: p, keys: store.approvalKeys, feedback: store.approvalFeedback?.frame(),
                                         maxHeight: contentMaxHeight - Self.topPadding - Self.bottomPadding)
                }
                .id(p.id)
            }

            // The recording strip can already be showing the next question.
            // Read the request from this card, including when it moves up.
            if store.displayedPermission == nil && shouldShowChatTitlePill {
                ChatTitlePill(
                    text: chatTitlePillText,
                    request: displayedRequest,
                    contentMaxWidth: contentMaxWidth
                )
            }
            // An approval card needs the room and the user's attention.
            if store.displayedPermission == nil, !store.taskSteps.isEmpty {
                // Leave room for the question and the beginning of the reply
                // even when both cards have a long plan.
                AgentTaskStepsView(steps: store.taskSteps, isCompleted: store.streamCompleted,
                                   maximumHeight: max(AnswerExtent.briefSteps,
                                                      contentMaxHeight - (store.streamingText.isEmpty ? 86 : 148)))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stepsHeight = $0 }
            }
        }
    }

    private func renderedBlocks(_ blocks: [UIBlock]) -> some View {
        VStack(alignment: .leading, spacing: Self.pillSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                // useful_actions (and legacy useful_links) are special-cased so
                // the selection-marker chip + chip-click hooks wire through the
                // same `UsefulLinksSelectionState` the hotkey controller drives.
                // All other blocks pass through the registry untouched.
                if case .usefulActions(let payload) = block {
                    ActionsBlockView(
                        block: payload,
                        selectionState: usefulLinksSelectionState
                    )
                } else if case .usefulLinks(let payload) = block {
                    UsefulLinksBlockView(
                        block: payload,
                        selectionState: usefulLinksSelectionState
                    )
                } else {
                    BlockRendererRegistry.view(for: block, sources: store.sources)
                }
            }
        }
    }

    private var shouldShowChatTitlePill: Bool { displayedRequest != nil }

    var displayedRequest: String? {
        guard store.status != .failed, store.hasAnswerContent,
              let request = store.chatTitle, !request.isEmpty else { return nil }
        return request
    }

    var chatTitlePillText: String {
        displayedRequest == nil ? "" : "You"
    }

    private var displayBlocks: [UIBlock] {
        if !store.blocks.isEmpty {
            // Text answers are rendered inside Pill 2's streaming
            // typewriter, not via the block renderer — filter them out
            // so they don't double-render under the pill.
            return store.blocks.filter { block in
                if case .textAnswer = block { return false }
                return true
            }
        }

        if store.status == .failed {
            let issue = store.errorCode.flatMap(AgentActionIssue.init(rawValue:))
            let code = issue == nil && store.errorCode != "native_agent" ? store.errorCode : nil
            return [
                .stateError(StateErrorBlock(
                    title: issue?.title ?? "Agent error",
                    subtitle: code,
                    message: store.errorMessage ?? "Request failed.",
                    code: code,
                    retryable: store.isErrorRetryable
                ))
            ]
        }

        return []
    }
}

/// A speaker label with the submitted request.
private struct ChatTitlePill: View {
    @Environment(\.islandEdgeStyle) private var edge
    let text: String
    let request: String?
    /// Cap on the title chip's width. Driven from the host's `contentMaxWidth`
    /// (the island's compactWidth) so a long request title spans the full
    /// Dynamic Island width instead of the legacy fixed 336pt.
    var contentMaxWidth: CGFloat = AgentAnswerBodyView.panelWidth
    /// Keep the speaker label compact beside the request.
    private static let font: Font = .system(size: 11, weight: .semibold)

    var body: some View {
        // Subtask C: "для нейминга поле сделать поуже надо" — the chip
        // hugs its text instead of stretching to the panel width, pinned
        // leading inside the wider VStack so it sits flush with Pill 2.
        // Keep the speaker label intact. Let the request wrap on three lines
        // rather than overflowing the panel.
        HStack(spacing: 6) {
            if edge {
                Image(systemName: "quote.opening")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.58))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(Self.font)
                .foregroundColor(edge ? .white.opacity(0.72) : .primary)
                .lineLimit(1)
                .fixedSize()
            if let request {
                Text(verbatim: request.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                    .font(.system(size: 11.5))
                    .lineLimit(3)
                    .allowsTightening(true)
                    .truncationMode(.middle)
                    .padding(.leading, 3)
                    .help(Text(verbatim: request))
                    .accessibilityLabel(Text(verbatim: request))
            }
        }
        // Padding shrunk alongside the font (Subtask A): 12/8 → 9/4 so
        // the capsule's intrinsic envelope tracks the smaller glyphs
        // and the whole chip lands in the ~21pt-tall neighbourhood.
        .padding(.horizontal, edge ? 12 : 9)
        .padding(.vertical, edge ? 7 : 4)
        // Hug short titles, but CAP at the panel width so a long title
        // truncates instead of overflowing. The old `.fixedSize(horizontal:
        // true)` was the bug: it forced the full single-line text width
        // regardless of the parent, so a long title pushed the hosting
        // view past `panelWidth` and the NSWindow clipped every pill on
        // the right edge.
        .frame(maxWidth: contentMaxWidth, alignment: .leading)
        .background {
            if !edge { Capsule(style: .continuous).fill(.thickMaterial) }
        }
        .overlay(alignment: .bottom) {
            if edge {
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.horizontal, 12)
            } else {
                Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            }
        }
    }
}

/// Only user-facing Markdown belongs in the reply.
private struct ToolLabelPill: View {
    @Environment(\.islandEdgeStyle) private var edge
    let text: String
    let isCompleted: Bool
    let maxBodyHeight: CGFloat
    static let verticalPadding: CGFloat = 5
    private static let cornerRadius: CGFloat = 16
    /// Measured height of the streamed markdown body. A bare ScrollView is
    /// GREEDY: without an external constraint `.frame(maxHeight:)` resolves
    /// to the full cap even for a one-line answer (the legacy NSPanel host
    /// used to clamp this from outside; the island host does not). Sizing
    /// the frame to the measured content keeps the capsule as small as the
    /// answer until the cap kicks in. The card uses the same number to ask
    /// for more room.
    @Binding var answerBodyHeight: CGFloat
    @Environment(\.islandAnswerHitBridge) private var answerHitBridge
    @Environment(\.hasLiveAnswerRegion) private var hasLiveAnswerRegion

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let answerHitBridge, !hasLiveAnswerRegion {
                answerViewport.islandHoverHitRegion(bridge: answerHitBridge, surface: .agentAnswer)
            } else {
                answerViewport
            }
            Spacer(minLength: 0)
        }
        // Subtask A: paddings 12/8 → 9/5 so the capsule chrome doesn't
        // dwarf the body content. The body itself (MarkdownBodyText
        // 12pt with lineSpacing 2pt) is unchanged so the streamed
        // answer stays legible.
        .padding(.horizontal, edge ? 12 : 9)
        .padding(.vertical, Self.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !edge {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .fill(.thickMaterial)
            }
        }
        .overlay {
            if !edge {
                ShineBorderView(shape: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous),
                                lineWidth: 1.2)
            }
        }
    }

    private var answerViewport: some View {
        ScrollView(.vertical) {
            MarkdownBodyText(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerBodyHeight = $0 }
        }
        .frame(height: min(max(answerBodyHeight, 1), maxBodyHeight))
        .defaultScrollAnchor(isCompleted ? .top : .bottom)
        .id(isCompleted)
        .scrollContentBackground(.hidden)
    }
}
