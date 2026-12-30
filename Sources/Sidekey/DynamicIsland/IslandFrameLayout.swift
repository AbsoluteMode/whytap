import AppKit
import CoreGraphics
import Foundation

/// Geometry for the Edge host, panels and hit regions in AppKit coordinates.
/// Display selection uses the physical safe area and auxiliary regions.
/// Edge positions are relative to the selected display's visible frame.
enum IslandFrameLayout {

    // MARK: - Side panel widths (primary tunable knobs)

    /// Width of the LEFT side of the pill (the orb-bearing half).
    /// Sized to fit the main `VoiceOrbView` (`compactHeight - 4` ≈ 34pt
    /// at the default 38pt notch height) with ~18pt horizontal breathing
    /// room across the orb's frame.
    ///
    /// Current visual pass widens the island by 5pt on each side.
    static let leftSideWidth: CGFloat = 70

    /// Width of the RIGHT side of the pill (the trigger-orb half).
    /// Sized to fit the two 28pt PDF mini-orbs + their 8pt inter-slot
    /// spacing (= 64pt) with a little breathing room around the band
    /// after the latest 5pt widening.
    ///
    /// Current visual pass widens the island by 5pt on each side.
    static let rightSideWidth: CGFloat = 70

    /// Width the island grows LEFTWARD when a left-side notification is
    /// shown. The notification surface joins the island's left edge,
    /// extending the compact frame in the `-x` direction by this amount
    /// while the right edge stays pinned to the island.
    static let leftNotificationWidth: CGFloat = 300

    // MARK: agent surfaces (island agent flow)

    /// VERTICAL gap between the island capsule row and the agent answer
    /// panel below it (answer-panel top padding + `answerRect.y` offset).
    /// The wing itself no longer uses this as a horizontal seam — it sits
    /// flush against the capsule, reading as the island stretching rather
    /// than a separate component.
    static let agentWingGap: CGFloat = 8
    /// Maximum live dictation width. Once reached, the ticker scrolls inside it.
    static let agentWingRecordingWidth: CGFloat = 260
    /// Wing width while composing text (R-Cmd tap input field).
    static let agentWingComposingWidth: CGFloat = 300
    /// Collapsed acting-slot width (the "thinking…" activity ticker). Sized to
    /// hug the dot + the longest category label ("transcribing…") so the
    /// leading-aligned content begins flush at the camera's right edge (band
    /// left) and the capsule barely grows — the indicator stays NEXT to the
    /// camera instead of drifting out to the right.
    static let agentWingActingWidth: CGFloat = 120
    /// Close-controls slot width (the `[Esc] [✕]` cluster shown in the wing
    /// while the answer card is up). Sized to hug "Esc" + gap + the ✕ glyph
    /// plus horizontal breathing room.
    static let agentWingAnswerControlsWidth: CGFloat = 76
    /// Transient STT-failure notice width. Wider than the acting slot because
    /// its messages are full sentences ("Connect an agent in Settings"); kept
    /// separate so shrinking the acting slot doesn't truncate the notice.
    static let agentWingFailedWidth: CGFloat = 220
    /// Maximum failed Drop face width. The actual width hugs the measured
    /// message plus Retry/Close controls (`IslandDeliveryFailureView`).
    static let agentWingDeliveryFailedWidth: CGFloat = 290
    /// Horizontal window extension to the right when agent is active. The
    /// agent phase content begins in the right band (inside the capsule) and
    /// the form grows only by the widest face's overflow, so the reserved
    /// rightward zone is the composing face's EXTENSION. (`rightAgentZoneWidth`
    /// keeps the wider value below for window/row reservation — see note.)
    ///
    /// Window reservation note: the host window / row still reserve the full
    /// widest-face width (`agentWingComposingWidth`) so the answer panel and
    /// the transparent agent zone have ample room. The visible island FORM,
    /// however, grows only by the per-face EXTENSION (`agentWingExtension`).
    /// The extra reserved width is transparent and harmless.
    static let rightAgentZoneWidth: CGFloat = agentWingComposingWidth + answerCloseReach

    /// An answer's × stands beside its card, on the side away from the light.
    /// Tools can push the card to either end of the host, so both margins
    /// keep room for the button.
    static let answerCloseReach: CGFloat = 32

    /// How much of any agent phase face is hosted INSIDE the compact capsule.
    /// The content begins where the passive hints begin — in the right band,
    /// just after the notch gap — so exactly the right band's width fits
    /// inside the capsule before the island form has to grow.
    static let agentWingInCapsuleWidth: CGFloat = rightSideWidth

    /// How far the island form must grow RIGHTWARD to host a face of
    /// `faceWidth`: only the part that overflows the right band
    /// (`faceWidth - agentWingInCapsuleWidth`), clamped at 0 for faces that
    /// already fit inside the band. The first `agentWingInCapsuleWidth` of
    /// every face sits inside the compact capsule; this is the remainder.
    static func agentWingExtension(faceWidth: CGFloat) -> CGFloat {
        max(0, faceWidth - agentWingInCapsuleWidth)
    }

    // MARK: - Adaptive (content-sized) wing width

    /// Floor for a content-sized wing face — keeps the capsule from
    /// collapsing below a legible minimum (and guards a zero measurement).
    static let adaptiveWingFloor: CGFloat = 72

    /// Adaptive width of a content-sized wing face: the measured content
    /// width (rendered text + horizontal padding) clamped into
    /// `[adaptiveWingFloor, cap]`. `cap` is the face's established maximum
    /// (e.g. `agentWingComposingWidth` 300).
    static func adaptiveWingWidth(measuredContentWidth: CGFloat, cap: CGFloat) -> CGFloat {
        min(max(measuredContentWidth, adaptiveWingFloor), cap)
    }

    /// Extension of the RECORDING form — the single source of truth for the
    /// answer panel's right-edge alignment (both the rendered trailing pad in
    /// `IslandView.agentAnswerLayer` and the `IslandAgentHitZones.answerRect`
    /// math). Keeping the formula here means the panel and its hit zone can
    /// never drift apart.
    static let agentWingRecordingExtension: CGFloat =
        agentWingExtension(faceWidth: agentWingRecordingWidth)

    /// Width of the SINGLE black island surface once the agent phase content
    /// lives INSIDE the capsule (no separate wing component). The island is
    /// one continuous shape that stretches rightward by the active face's
    /// EXTENSION (the part that overflows the right band): `compactWidth +
    /// extension`. The first `agentWingInCapsuleWidth` of the face is hosted
    /// inside the compact capsule's right band, so only the remainder grows
    /// the form. When there is no extension (`extension == 0`, face fits the
    /// band) this collapses to the bare compact capsule, so the no-agent
    /// island is unchanged. The surface is leading-anchored at the capsule's
    /// left edge, so growing it never moves the camera — only the right edge
    /// (and its bottom-trailing rounded corner) travels.
    static func mergedCapsuleWidth(compactWidth: CGFloat, extension wingExtension: CGFloat) -> CGFloat {
        compactWidth + max(0, wingExtension)
    }
    /// Answer panel column width (matches the legacy response pill width).
    static let agentAnswerPanelWidth: CGFloat = 336
    /// Vertical window extension below the capsule reserved for the answer
    /// panel (content height is hit-test gated, window stays allocated).
    static let agentAnswerZoneHeight: CGFloat = 480

    /// Shared width reserved between the outer bands. Keep the existing
    /// 310 pt Edge command width independent of the selected Mac's camera.
    static let syntheticNotchWidth: CGFloat = 170

    // MARK: - Compact-height clamping

    /// Lower bound on compact pill height. Below this the orbs can't be
    /// visually distinguished. 24pt matches
    /// the classic external-monitor menu-bar height.
    static let minCompactHeight: CGFloat = 24

    /// Upper bound on compact pill height. Beyond this the pill starts
    /// to dwarf the actual menu bar.
    static let maxCompactHeight: CGFloat = 44

    /// Fallback when the menu-bar height can't be inferred. 32pt is the
    /// midpoint of `[minCompactHeight, maxCompactHeight]`.
    static let defaultCompactHeight: CGFloat = 32

    // MARK: - Camera-shape radii

    /// The island is pinned to the top screen edge, so the top corners
    /// stay square like the physical camera cutout.
    static let cameraTopCornerRadius: CGFloat = 0

    /// Bottom corners use the fuller notch/camera radius while the surface
    /// itself is still rendered with SwiftUI's continuous corner geometry.
    static func cameraBottomCornerRadius(compactHeight: CGFloat) -> CGFloat {
        min(10, max(0, compactHeight * 0.32))
    }

    /// While the meeting nudge is attached directly below the island,
    /// the bottom edge becomes square so both panels read as one joined
    /// surface instead of leaving blue wedges at the corners.
    static func cameraBottomCornerRadius(
        compactHeight: CGFloat,
        meetingSuggestionActive: Bool
    ) -> CGFloat {
        meetingSuggestionActive ? 0 : cameraBottomCornerRadius(compactHeight: compactHeight)
    }

    // MARK: - Notch detection

    /// A non-zero `NSScreen.safeAreaInsets.top` is Apple's notched-screen
    /// sentinel on macOS 12+. We additionally require both aux areas to
    /// be present and non-empty before believing in a real notch — see
    /// `notchMetrics(safeAreaTopInset:auxiliaryTopLeftArea:auxiliaryTopRightArea:)`.
    static func hasNotch(safeAreaTopInset: CGFloat) -> Bool {
        safeAreaTopInset > 0
    }

    // MARK: - Menu-bar height

    /// `frame.maxY - visibleFrame.maxY` — canonical way to measure the
    /// menu-bar's vertical contribution on a given screen. On notched
    /// MacBooks this returns ~38pt (matches the notch height); on
    /// non-notched / external monitors it returns 24pt (the classic
    /// menu bar). If the menu bar is auto-hidden, returns 0.
    static func menuBarHeight(frame: NSRect, visibleFrame: NSRect) -> CGFloat {
        frame.maxY - visibleFrame.maxY
    }

    private static func clampedCompactHeight(_ rawHeight: CGFloat) -> CGFloat {
        guard rawHeight > 0 else { return defaultCompactHeight }
        return min(max(rawHeight, minCompactHeight), maxCompactHeight)
    }

    /// Clamps the raw menu-bar height into the compact-pill height
    /// range. If the input is non-positive (e.g. menu bar auto-hidden
    /// or unknown), returns `defaultCompactHeight`.
    static func compactHeight(menuBarHeight: CGFloat) -> CGFloat {
        clampedCompactHeight(menuBarHeight)
    }

    /// Real notched displays report the camera band through
    /// `safeAreaInsets.top`. Prefer that over the menu-bar visible-frame
    /// delta because some scaled/resolution combinations differ by a
    /// point or more.
    static func compactHeight(
        menuBarHeight: CGFloat,
        safeAreaTopInset: CGFloat,
        isRealNotch: Bool
    ) -> CGFloat {
        if isRealNotch {
            return clampedCompactHeight(safeAreaTopInset)
        }
        return compactHeight(menuBarHeight: menuBarHeight)
    }

    // MARK: - Notch metrics

    /// The display resolver uses the hardware cutout to select a screen
    /// when a preferred display is unavailable.
    struct NotchMetrics: Equatable {
        /// Horizontal width of the notch (or synthetic gap on
        /// non-notched screens).
        let width: CGFloat

        /// `true` if both aux areas were present and the safe-area
        /// inset was positive (i.e. there is a real hardware notch).
        /// `false` on external monitors and on degenerate inputs.
        let isRealNotch: Bool

        /// X coordinate of the LEFT edge of the notch in the screen's
        /// frame-relative coordinate system. `nil` when `isRealNotch`
        /// is `false` (caller should center on `frame.midX` instead).
        let leftEdgeX: CGFloat?
    }

    /// Resolves the notch metrics for a given screen. Defensive: even
    /// if `safeAreaTopInset > 0`, we require both aux areas to be
    /// non-empty before treating the layout as notched. On any failure
    /// path we return the synthetic placeholder so callers can fall
    /// back to a centered layout.
    static func notchMetrics(
        safeAreaTopInset: CGFloat,
        auxiliaryTopLeftArea: NSRect?,
        auxiliaryTopRightArea: NSRect?
    ) -> NotchMetrics {
        guard
            hasNotch(safeAreaTopInset: safeAreaTopInset),
            let auxLeft = auxiliaryTopLeftArea,
            let auxRight = auxiliaryTopRightArea,
            !auxLeft.isEmpty,
            !auxRight.isEmpty
        else {
            return NotchMetrics(
                width: syntheticNotchWidth,
                isRealNotch: false,
                leftEdgeX: nil
            )
        }
        let leftEdge = auxLeft.maxX
        let rightEdge = auxRight.minX
        let width = max(0, rightEdge - leftEdge)
        // If the aux areas overlap (theoretically impossible but
        // we don't trust AppKit blindly), fall back to synthetic.
        guard width > 0 else {
            return NotchMetrics(
                width: syntheticNotchWidth,
                isRealNotch: false,
                leftEdgeX: nil
            )
        }
        return NotchMetrics(
            width: width,
            isRealNotch: true,
            leftEdgeX: leftEdge
        )
    }

    static func notchMetrics(on screen: IslandScreenDescriptor) -> NotchMetrics {
        notchMetrics(
            safeAreaTopInset: screen.safeAreaTopInset,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea
        )
    }

    // MARK: - Edge host and adjacent windows

    static func islandFrame(on screen: IslandScreenDescriptor) -> NSRect {
        screen.edge.compactFrame(in: screen.visibleFrame)
    }

    static func hostPanelFrame(
        on screen: IslandScreenDescriptor,
        expanded: Bool = true,
        agentActive: Bool = false
    ) -> NSRect {
        var rect = islandFrame(on: screen)
        let extra = (expanded ? IslandDropModeControl.hoverPanelHeight : 0)
            + (agentActive ? agentWingGap + agentAnswerZoneHeight : 0)
        rect.origin.y -= extra
        rect.size.height += extra
        if agentActive { rect.size.width += rightAgentZoneWidth }
        return rect
    }

    /// Leave room for previews on either side of the command panel.
    static func leftNotificationFrame(
        on screen: IslandScreenDescriptor,
        expanded: Bool = true
    ) -> NSRect {
        let rect = islandFrame(on: screen)
        return expanded ? rect.union(rect.offsetBy(dx: -leftNotificationWidth, dy: 0)) : rect
    }

    static func notificationPanelFrame(
        on screen: IslandScreenDescriptor, pillWidth: CGFloat = IslandNotificationPill.pillMaxWidth,
        companions: EdgePopupLayout? = nil
    ) -> NSRect {
        let layout = companions ?? EdgePopupLayout(anchor: screen.edge)
        let pill = layout.place(CGSize(width: ceil(pillWidth), height: IslandNotificationPill.pillHeight),
                                in: screen.visibleFrame)
        return IslandNotificationPill.panelFrame(around: pill, side: screen.edge.side)
    }
}
