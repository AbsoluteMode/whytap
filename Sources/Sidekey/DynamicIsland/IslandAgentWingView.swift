import AppKit
import SwiftUI

/// The agent wing CONTENT: the inner faces drawn INSIDE the island's
/// single black surface (no background of its own). Faces: an inline text
/// field while composing, a live transcript ticker while recording, a
/// collapsed activity slot while the agent works, and a transient failure
/// notice. The black capsule + its rounded corners are owned by
/// `IslandCameraSurface`, which stretches rightward to host these faces;
/// this view only lays out the content so the island reads as one
/// continuous surface, not a separate bordered component. The composing face is
/// passive: the key-capable text view lives in `IslandAgentComposerPanel`,
/// positioned over this slot by `IslandPanel`.
struct IslandAgentWingView: View {
    let wing: IslandAgentFlowStore.Wing
    /// Width the active face is laid out at. The flow store supplies the
    /// same value to this face, the capsule, and AppKit's hit zones.
    let faceWidth: CGFloat
    let activityLabel: String
    var recordingProviderBrand: TranscriptionProviderBrand? = nil
    let height: CGFloat
    let onComposingFocusChange: (Bool) -> Void
    var feedback: ApprovalFeedback? = nil
    var resultOnly = false
    var showsEscape = true
    var onCloseAnswer: () -> Void = {}

    /// Horizontal padding inside recording/composing faces.
    static let contentHorizontalPadding: CGFloat = 12

    /// Composer placeholder. Shared with `IslandView`'s width measurement so
    /// the composing face is never narrower than the full placeholder — an
    /// empty field used to collapse to the adaptive floor and truncate this
    /// to "Ask the a…".
    static let composerPlaceholder = "Ask the agent…"

    /// Composer placeholder shown when the surface belongs to the Google-search
    /// gesture (R-Option). Width measurement stays on `composerPlaceholder` —
    /// both strings are short and the adaptive floor handles the difference.
    static let googleComposerPlaceholder = "Google it…"

    /// True while the current on-screen surface belongs to the Google-search
    /// gesture rather than the agent. Drives the placeholder text rendered by
    /// the companion `IslandAgentComposerPanel`. Bound from `IslandView` via
    /// `agentFlow.activeSourceIsGoogle`; defaults to `false`.
    var isGoogle: Bool = false
    var deliveryHitBridge: IslandHoverHitBridge? = nil
    var onRetryDelivery: () -> Void = {}
    var onDismissDeliveryFailure: () -> Void = {}
    var recordingViewportWidth: CGFloat = IslandFrameLayout.agentWingRecordingWidth
    var onRecordingTextWidthChange: (CGFloat, String) -> Void = { _, _ in }

    /// Shown until the first non-empty live partial.
    static let recordingPlaceholder = "listening…"

    /// Extra width reserved past the measured text so the caret (and one more
    /// glyph) has room before the capsule has to grow again — keeps growth from
    /// lagging a character behind the typing.
    static let composingCaretSlack: CGFloat = 10

    /// Width of the composing capsule face for the currently typed `text`.
    /// Grows with the text from the placeholder floor (so an empty field opens
    /// snug, never cramped) up to `IslandFrameLayout.agentWingComposingWidth`;
    /// past the cap the capsule stops and the composer field scrolls to the
    /// caret instead of widening forever. This is the SINGLE source of truth
    /// for the composing width — the black capsule path (`IslandView`), the
    /// wing hit zone, and the composer field rect (`IslandPanel`) all read it,
    /// so they can never drift apart and leak text onto the desktop.
    // WHY: docs/decisions/2026-06-15-composer-capsule-grows-with-text.md
    static func composingFaceWidth(text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        func rendered(_ string: String) -> CGFloat {
            ceil((string as NSString).size(withAttributes: [.font: font]).width)
        }
        let content = max(rendered(text), rendered(composerPlaceholder))
            + contentHorizontalPadding * 2
            + composingCaretSlack
        return IslandFrameLayout.adaptiveWingWidth(
            measuredContentWidth: content,
            cap: IslandFrameLayout.agentWingComposingWidth
        )
    }

    /// Layout of the breathing provider mark inside the right wing.
    static let recordingMarkSide: CGFloat = 16
    static let recordingMarkSpacing: CGFloat = 7
    /// Slightly tighter leading inset when the mark is present, so the mark
    /// optically aligns where the bare text used to start.
    static let recordingMarkLeadingPadding: CGFloat = 10

    private static let recordingTrailingPadding: CGFloat = 1
    private static let recordingFont = NSFont.systemFont(ofSize: IslandLiveTextTickerModel.fontSize, weight: .medium)
    private static let recordingPlaceholderWidth = measuredRecordingTextWidth(recordingPlaceholder)

    private static func measuredRecordingTextWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: recordingFont]).width)
    }

    private static func recordingLeadingWidth(providerMarkVisible: Bool) -> CGFloat {
        providerMarkVisible
            ? recordingMarkLeadingPadding + recordingMarkSide + recordingMarkSpacing
            : contentHorizontalPadding
    }

    static func recordingFaceWidth(textWidth: CGFloat, providerMarkVisible: Bool,
                                   maximum: CGFloat = IslandFrameLayout.agentWingRecordingWidth) -> CGFloat {
        let measured = recordingLeadingWidth(providerMarkVisible: providerMarkVisible) + max(
            recordingPlaceholderWidth + contentHorizontalPadding,
            textWidth + recordingTrailingPadding
        )
        return min(
            maximum,
            max(IslandFrameLayout.agentWingInCapsuleWidth, measured)
        )
    }

    static func actingMeasuredContentWidth(
        label: String,
        providerMarkVisible: Bool
    ) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let textWidth = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        if providerMarkVisible {
            return textWidth
                + recordingMarkSide
                + recordingMarkSpacing
                + recordingMarkLeadingPadding
                + 10
        }
        // dot (6) + HStack spacing (6) + leading/trailing padding (10 x 2)
        return textWidth + 6 + 6 + 20
    }

    static func actingFaceWidth(
        label: String,
        providerMarkVisible: Bool
    ) -> CGFloat {
        IslandFrameLayout.adaptiveWingWidth(
            measuredContentWidth: actingMeasuredContentWidth(
                label: label,
                providerMarkVisible: providerMarkVisible
            ),
            cap: IslandFrameLayout.agentWingActingWidth
        )
    }

    private var isComposingFace: Bool {
        if case .composing = wing { return true }
        return false
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.islandEdgeStyle) private var edge

    var body: some View {
        // Each face carries `.transition(.identity)` so a face↔face swap is an
        // INSTANT replace, never a cross-dissolve. The recording→thinking swap
        // used to cross-fade under the island's `wingFaceID` spring (driven from
        // `IslandView`): for one frame the live words AND the "thinking…" slot
        // were both on screen — worsened by a late final STT partial that
        // re-rendered fresh words a tick before the phase flipped (the drop
        // phase reaches the store via RunLoop.main). A child `.animation(nil)`
        // can't override that parent-driven transition; `.transition(.identity)`
        // on the conditional branches can — the outgoing face is removed
        // instantly, so there is no lingering ghost. The island's width/offset
        // still springs (that animation lives on `IslandView`, not here), and
        // the acting label keeps its own in-place transition for label↔label
        // changes (e.g. "thinking…" → a tool name).
        Group {
            switch wing {
            case .editHint(let shortcut, let gesture):
                DropEditHint(shortcut: shortcut, gesture: gesture)
                    .frame(width: faceWidth, height: height)
                    .transition(.identity)
            case .recording(let transcript):
                // Live transcript ticker only — no waveform. The orb (left of
                // the notch) already pulses on the voice; a second voice-reactive
                // waveform in the wing read as a duplicate. Leading-aligned so the
                // text sits flush after the notch — exactly where the waveform
                // used to begin — leaving no gap on the left.
                HStack(spacing: recordingProviderBrand == nil ? 0 : Self.recordingMarkSpacing) {
                    if let recordingProviderBrand {
                        IslandProviderBreathingIcon(brand: recordingProviderBrand)
                            .frame(
                                width: Self.recordingMarkSide,
                                height: Self.recordingMarkSide
                            )
                    }
                    let animated = !reduceMotion && LiveTextTicker.canDrawPerCharacter(transcript)
                    ZStack(alignment: .leading) {
                        if transcript.isEmpty {
                            Text(Self.recordingPlaceholder)
                                .font(.system(size: IslandLiveTextTickerModel.fontSize, weight: .medium))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if !animated {
                            // The plain-text fallback draws the whole shaped
                            // line at once; the tail of the transcript shows.
                            IslandPlainLiveText(text: transcript) { shown, text in
                                guard !shown.isEmpty else { return }
                                onRecordingTextWidthChange(Self.measuredRecordingTextWidth(shown), text)
                            }
                        }
                        if animated {
                            // Always in the tree while recording, so the first
                            // words gather too; a face rebuilt mid-take shows
                            // its text at once (`prime`). Text that needs the
                            // whole line shaped (Arabic, Hebrew, Indic) stays
                            // plain: drawn per character it would lose its
                            // joining and its right-to-left order.
                            IslandLiveTextTicker(
                                text: transcript,
                                visibleWidth: faceWidth - Self.recordingLeadingWidth(
                                    providerMarkVisible: recordingProviderBrand != nil
                                ) - Self.recordingTrailingPadding
                            ) { width in
                                onRecordingTextWidthChange(width, transcript)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                }
                .padding(
                    .leading,
                    recordingProviderBrand == nil
                        ? Self.contentHorizontalPadding
                        : Self.recordingMarkLeadingPadding
                )
                .padding(.trailing, Self.recordingTrailingPadding)
                // The outer clip moves with the revealed text. The fixed
                // viewport starts scrolling only at the maximum width.
                .frame(width: recordingViewportWidth, height: height)
                .transition(.identity)
            case .acting:
                HStack(spacing: recordingProviderBrand == nil ? 6 : Self.recordingMarkSpacing) {
                    if let recordingProviderBrand {
                        IslandProviderBreathingIcon(brand: recordingProviderBrand)
                            .frame(
                                width: Self.recordingMarkSide,
                                height: Self.recordingMarkSide
                            )
                    } else {
                        Circle()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 6, height: 6)
                            .modifier(IslandAgentPulse())
                    }
                    Text(activityLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(activityLabel)
                        .transition(edge ? (reduceMotion ? .identity : .opacity)
                                         : .opacity.combined(with: .move(edge: .bottom)))
                }
                .padding(
                    .leading,
                    recordingProviderBrand == nil
                        ? 10
                        : Self.recordingMarkLeadingPadding
                )
                .padding(.trailing, 10)
                // Leading-aligned so the dot begins flush at the camera's right
                // edge (band left), not centred — centring left a wide gap
                // between the camera and the "thinking…" ticker.
                .frame(width: faceWidth, height: height, alignment: .leading)
                .transition(.identity)
            case .actionCompleted:
                ActionResultMark(.completed)
                    .frame(width: faceWidth, height: height)
                    .allowsHitTesting(false)
                    .transition(.identity)
            case .failed(let message):
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(width: faceWidth, height: height, alignment: .leading)
                    .transition(.identity)
            case .deliveryFailed(let message):
                IslandDeliveryFailureView(message: message, height: height,
                    hitBridge: deliveryHitBridge, onRetry: onRetryDelivery, onDismiss: onDismissDeliveryFailure)
                    .transition(.identity)
            case .composing:
                // The visible text field lives in `IslandAgentComposerPanel`
                // (positioned over this slot by `IslandPanel`). The placeholder
                // selection is computed here so the flag → string mapping has
                // a single home; `IslandPanel` reads `isGoogle` from the flow
                // store and passes the resolved string to the composer panel.
                let placeholder = isGoogle ? Self.googleComposerPlaceholder : Self.composerPlaceholder
                Color.clear
                    .frame(width: faceWidth, height: height)
                    .transition(.identity)
                    .accessibilityLabel(placeholder)
            case .answerControls:
                // Share the existing face and its exact width. Never overlay
                // the decision on a second, actionable close glyph.
                TimelineView(.animation(minimumInterval: 1 / 60, paused: feedback?.holding ?? true)) { _ in
                    let frame = feedback?.frame()
                    ZStack {
                        if edge {
                            if !resultOnly && (frame?.controls ?? 1) > 0 {
                                EdgeCloseButton(width: faceWidth, height: height, showsEscape: showsEscape,
                                                label: "Close", action: onCloseAnswer)
                                    .opacity(frame?.controls ?? 1)
                                    .allowsHitTesting(frame == nil)
                                    .accessibilityHidden(frame != nil)
                            }
                            if !resultOnly && showsEscape, let frame {
                                EdgeCloseLabel.escape
                                    .offset(x: -21)
                                    .opacity(1 - frame.controls)
                                    .allowsHitTesting(false)
                            }
                        } else {
                            // Idle feedback is passive. Escape still closes the answer.
                            if showsEscape && !resultOnly {
                                let mark = reduceMotion ? (frame == nil ? 0.0 : 1.0) : (frame?.opacity(reduceMotion: false) ?? 0)
                                Text("Esc")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .offset(x: -10 - 14 * mark)
                            }
                            if !resultOnly && (frame?.controls ?? 1) > 0 {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .offset(x: showsEscape ? 12 : 0)
                                    .opacity(frame?.controls ?? 1)
                                    .accessibilityElement()
                                    .accessibilityLabel("Close")
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction { onCloseAnswer() }
                                    .accessibilityHidden(frame != nil)
                            }
                        }
                        if let frame {
                            ActionResultMark(.decision(frame))
                                .accessibilityAction(.escape) { onCloseAnswer() }
                                .accessibilityAction(named: "Close") { onCloseAnswer() }
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: faceWidth, height: height)
                }
                .frame(width: faceWidth, height: height)
                .transition(.identity)
            case .hidden:
                EmptyView()
            }
        }
        .onChange(of: isComposingFace) { _, isComposing in
            onComposingFocusChange(isComposing)
        }
        .onAppear {
            if isComposingFace {
                onComposingFocusChange(true)
            }
        }
    }
}

/// Soft opacity pulse for the acting indicator dot.
private struct IslandAgentPulse: ViewModifier {
    @State private var dim = false
    func body(content: Content) -> some View {
        content
            .opacity(dim ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}
