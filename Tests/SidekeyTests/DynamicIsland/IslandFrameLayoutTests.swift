import AppKit
import XCTest
@testable import Sidekey

/// Pure-function tests for `IslandFrameLayout`. We avoid constructing a
/// real `NSScreen` (which is non-trivial — `NSScreen` has no public
/// initializer) by passing raw `CGRect` / `NSEdgeInsets` values to the
/// helper. The live `IslandPanel` call site is responsible for reading
/// those values off `NSScreen.main`.
///
/// **Geometry baseline (notched 14"/16" MBP):**
/// - `frame = {0, 0, 1512, 982}` (M1 14" Retina, points)
/// - `visibleFrame = {0, 76, 1512, 868}` (76pt Dock at bottom, 38pt menu bar at top)
/// - `safeAreaInsets.top = 38` (= notch / menu-bar height on macOS Tahoe)
/// - `auxLeft = {0, 944, 670, 38}` — top-left strip ending at notch.minX
/// - `auxRight = {842, 944, 670, 38}` — top-right strip starting at notch.maxX
/// - Notch range: `[670, 842]` (width 172, height 38, y origin 944)
final class IslandFrameLayoutTests: XCTestCase {

    // MARK: - Sizing constants

    func test_custom_tools_height_preserves_inline_panel_sizes() {
        XCTAssertEqual(IslandView.hoverPanelHeight(for: .history, toolCount: 13),
                       IslandDropModeControl.historyHoverPanelHeight)
        // The language pickers' drawer fits their four-row grid; see
        // IslandLanguagePickerGridTests.
        XCTAssertEqual(IslandView.hoverPanelHeight(for: .languagePicker, toolCount: 13),
                       IslandDropModeControl.languagePickerHoverPanelHeight)
        XCTAssertEqual(IslandView.hoverPanelHeight(for: .vocabularyEditor, toolCount: 13),
                       IslandDropModeControl.hoverPanelHeight)
    }

    func test_leftSideWidth_isTunablePositiveConstant() {
        // Side-panel widths are the primary visual knobs Maxim should
        // tune by hand. These broad assertions catch broken values; the
        // current visual pass has its exact baseline below.
        XCTAssertGreaterThan(IslandFrameLayout.leftSideWidth, 40)
        XCTAssertLessThan(IslandFrameLayout.leftSideWidth, 160)
    }

    func test_rightSideWidth_isTunablePositiveConstant() {
        XCTAssertGreaterThan(IslandFrameLayout.rightSideWidth, 40)
        XCTAssertLessThan(IslandFrameLayout.rightSideWidth, 240)
    }

    func test_sideBandsAddFivePointsOnEachSideOfWindow() {
        XCTAssertEqual(IslandFrameLayout.leftSideWidth, 70, accuracy: 0.001)
        XCTAssertEqual(IslandFrameLayout.rightSideWidth, 70, accuracy: 0.001)
    }

    func test_rightTriggerOrbGroupMovesSevenPointsRightFromSafeBaseline() {
        XCTAssertEqual(IslandFrameLayout.rightTriggerOrbGroupOffsetX, -3, accuracy: 0.001)
    }

    func test_hostPanelFrameExtendsBelowCompactIslandForHoverControls() {
        let compactFrame = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let hostFrame = IslandFrameLayout.hostPanelFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )

        XCTAssertEqual(hostFrame.width, compactFrame.width, accuracy: 0.001)
        XCTAssertEqual(hostFrame.maxY, compactFrame.maxY, accuracy: 0.001)
        XCTAssertEqual(
            hostFrame.height,
            compactFrame.height + IslandDropModeControl.hoverPanelHeight,
            accuracy: 0.001
        )
        XCTAssertLessThan(hostFrame.minY, compactFrame.minY)
    }

    func test_collapsedHostPanelFrameMatchesCompactIslandForLayoutHelper() {
        let compactFrame = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let collapsedFrame = IslandFrameLayout.hostPanelFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight,
            expanded: false
        )

        XCTAssertEqual(collapsedFrame, compactFrame)
    }

    // MARK: - Agent surfaces (wing right + answer zone below)

    func test_agentWingWidths_areTunablePositiveConstants() {
        XCTAssertEqual(IslandFrameLayout.agentWingGap, 8)
        XCTAssertGreaterThan(IslandFrameLayout.agentWingRecordingWidth, 200)
        XCTAssertGreaterThan(
            IslandFrameLayout.agentWingComposingWidth,
            IslandFrameLayout.agentWingRecordingWidth
        )
        XCTAssertLessThan(
            IslandFrameLayout.agentWingActingWidth,
            IslandFrameLayout.agentWingRecordingWidth
        )
        // The failure notice carries full-sentence messages, so it is wider
        // than the collapsed "thinking…" acting slot.
        XCTAssertGreaterThan(
            IslandFrameLayout.agentWingFailedWidth,
            IslandFrameLayout.agentWingActingWidth
        )
        // The wing is flush against the capsule (no horizontal seam), so the
        // rightward window zone is exactly the widest wing face.
        XCTAssertEqual(
            IslandFrameLayout.rightAgentZoneWidth,
            IslandFrameLayout.agentWingComposingWidth
        )
        XCTAssertEqual(IslandFrameLayout.agentAnswerPanelWidth, 336)
        XCTAssertGreaterThan(IslandFrameLayout.agentAnswerZoneHeight, 400)
    }

    func test_agentWingInCapsuleWidth_isRightBandWidth() {
        // The agent phase content begins in the right band (after the notch
        // gap), so exactly `rightSideWidth` of every face is hosted INSIDE
        // the compact capsule; only the remainder grows the island form.
        XCTAssertEqual(
            IslandFrameLayout.agentWingInCapsuleWidth,
            IslandFrameLayout.rightSideWidth,
            accuracy: 0.001
        )
    }

    func test_agentWingExtension_isFaceWidthMinusInCapsulePart_clampedAtZero() {
        // Faces that fit inside the band add no extension.
        XCTAssertEqual(IslandFrameLayout.agentWingExtension(faceWidth: 0), 0, accuracy: 0.001)
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(
                faceWidth: IslandFrameLayout.agentWingInCapsuleWidth
            ),
            0,
            accuracy: 0.001
        )
        // A face narrower than the band still clamps to 0 (never negative).
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(
                faceWidth: IslandFrameLayout.agentWingInCapsuleWidth - 10
            ),
            0,
            accuracy: 0.001
        )

        // The live faces grow the form only by their MISSING width
        // (faceWidth - 70): recording 260 -> 190, composing 300 -> 230,
        // acting 120 -> 50, failed 220 -> 150.
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(faceWidth: 260),
            190,
            accuracy: 0.001
        )
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(faceWidth: 300),
            230,
            accuracy: 0.001
        )
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(
                faceWidth: IslandFrameLayout.agentWingActingWidth
            ),
            50,
            accuracy: 0.001
        )
        XCTAssertEqual(
            IslandFrameLayout.agentWingExtension(
                faceWidth: IslandFrameLayout.agentWingFailedWidth
            ),
            150,
            accuracy: 0.001
        )
    }

    func test_agentWingRecordingExtension_matchesHelperOnRecordingWidth() {
        // The answer panel's right edge and its hit zone both key off the
        // recording-form extension; the constant must equal the general
        // helper applied to the recording face so the formula lives once.
        XCTAssertEqual(
            IslandFrameLayout.agentWingRecordingExtension,
            IslandFrameLayout.agentWingExtension(
                faceWidth: IslandFrameLayout.agentWingRecordingWidth
            ),
            accuracy: 0.001
        )
        XCTAssertEqual(IslandFrameLayout.agentWingRecordingExtension, 190, accuracy: 0.001)
    }

    func test_mergedCapsuleWidth_isCompactPlusExtension_anchoredInBand() {
        let compactWidth: CGFloat = 244

        // No extension: the merged surface is exactly the compact capsule —
        // a single black shape at the unchanged compact width, so the
        // no-agent island renders bit-for-bit as before.
        XCTAssertEqual(
            IslandFrameLayout.mergedCapsuleWidth(compactWidth: compactWidth, extension: 0),
            compactWidth,
            accuracy: 0.001
        )

        // Active face: the island form grows rightward only by the face's
        // EXTENSION (the part that doesn't fit in the right band). The first
        // `agentWingInCapsuleWidth` of the face sits inside the capsule.
        XCTAssertEqual(
            IslandFrameLayout.mergedCapsuleWidth(
                compactWidth: compactWidth,
                extension: IslandFrameLayout.agentWingExtension(
                    faceWidth: IslandFrameLayout.agentWingRecordingWidth
                )
            ),
            compactWidth + 190,
            accuracy: 0.001
        )
        // The widest face (composing) extension cannot exceed the reserved
        // right zone, so the stretched surface never overshoots the window.
        XCTAssertLessThanOrEqual(
            IslandFrameLayout.mergedCapsuleWidth(
                compactWidth: compactWidth,
                extension: IslandFrameLayout.agentWingExtension(
                    faceWidth: IslandFrameLayout.agentWingComposingWidth
                )
            ),
            compactWidth + IslandFrameLayout.rightAgentZoneWidth
        )
    }

    func test_hostPanelFrame_agentActive_extendsRightAndDown() {
        let base = IslandFrameLayout.hostPanelFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight,
            expanded: false
        )
        let agent = IslandFrameLayout.hostPanelFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight,
            expanded: false,
            agentActive: true
        )

        XCTAssertEqual(
            agent.maxX,
            base.maxX + IslandFrameLayout.rightAgentZoneWidth,
            accuracy: 0.5
        )
        XCTAssertEqual(agent.minX, base.minX, accuracy: 0.5)   // island does not slide off the notch
        XCTAssertEqual(agent.maxY, base.maxY, accuracy: 0.5)   // top stays pinned to the menu bar
        XCTAssertEqual(
            agent.height,
            base.height + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight,
            accuracy: 0.5
        )
    }

    // MARK: - Left notification frame (morphs island leftward)

    func test_leftNotificationFrameExpandsLeftFromCompact() {
        let compact = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let expanded = IslandFrameLayout.leftNotificationFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight,
            expanded: true
        )

        XCTAssertEqual(expanded.maxX, compact.maxX, accuracy: 0.5)        // right edge stays (joined to island)
        XCTAssertEqual(expanded.maxY, compact.maxY, accuracy: 0.5)        // top-flush, same top edge
        XCTAssertLessThan(expanded.minX, compact.minX)                    // extends left
        XCTAssertEqual(
            expanded.minX,
            compact.minX - IslandFrameLayout.leftNotificationWidth,
            accuracy: 0.5
        )
        XCTAssertEqual(expanded.height, compact.height, accuracy: 0.5)    // same height as the island
    }

    func test_collapsedLeftNotificationFrameMatchesCompact() {
        let compact = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let collapsed = IslandFrameLayout.leftNotificationFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight,
            expanded: false
        )

        XCTAssertEqual(collapsed, compact)
    }

    func test_panelWindowFrameStaysExpandedAcrossHoverStateChanges() {
        let compactFrame = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let expandedFrame = IslandFrameLayout.hostPanelFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )

        XCTAssertEqual(
            IslandPanelFramePolicy.windowFrame(
                compactFrame: compactFrame,
                expandedFrame: expandedFrame,
                acceptsExpandedHitTesting: false
            ),
            expandedFrame
        )
        XCTAssertEqual(
            IslandPanelFramePolicy.windowFrame(
                compactFrame: compactFrame,
                expandedFrame: expandedFrame,
                acceptsExpandedHitTesting: true
            ),
            expandedFrame
        )
    }

    func test_panelMouseEventsIgnoreHiddenHoverAreaWhileCollapsed() {
        let compactFrame = NSRect(x: 100, y: 300, width: 312, height: 38)
        let expandedFrame = NSRect(x: 100, y: 146, width: 312, height: 192)
        // Collapsed: only the compact pill is rendered, so only it is active.
        let activeFrames = [compactFrame]

        XCTAssertFalse(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: NSPoint(x: compactFrame.midX, y: compactFrame.midY),
                activeFrames: activeFrames
            ),
            "Closed island must still receive hover/clicks on the visible compact camera."
        )
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: NSPoint(x: expandedFrame.midX, y: expandedFrame.minY + 20),
                activeFrames: activeFrames
            ),
            "Hidden hover-panel area must be click-through while the island is collapsed."
        )
    }

    func test_panelMouseEventsAcceptExpandedHoverAreaWhileOpen() {
        let expandedFrame = NSRect(x: 100, y: 146, width: 312, height: 192)
        // Open: the expanded hover panel is rendered, so it is the active rect.
        let activeFrames = [expandedFrame]

        XCTAssertFalse(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: NSPoint(x: expandedFrame.midX, y: expandedFrame.minY + 20),
                activeFrames: activeFrames
            ),
            "Open hover controls must accept clicks across the rendered expanded panel."
        )
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: NSPoint(x: expandedFrame.maxX + 1, y: expandedFrame.midY),
                activeFrames: activeFrames
            )
        )
    }

    func test_mouseRoutingClaimsOnlyRenderedSurfaces_notTheBoundingGap() {
        // Regression: the island is a transparent, permanently agent-sized
        // window. It must stop ignoring the mouse ONLY over actually-rendered
        // surfaces (pill, wing, answer card) — never over the empty gap between
        // them. Collapsing those rects into one bounding union turned the gap
        // into a dead zone: `ignoresMouseEvents == false` there but `hitTest`
        // returns nil, so AppKit ATE the click/scroll/selection instead of
        // passing it to the app below — for the whole drop/agent cycle.
        let island = NSRect(x: 100, y: 300, width: 312, height: 38)
        let wing = NSRect(x: 412, y: 300, width: 40, height: 38)
        let answer = NSRect(x: 100, y: 100, width: 312, height: 180)
        let active = [island, wing, answer]

        // Inside the bounding box of island ∪ wing ∪ answer, but outside each.
        let gap = NSPoint(x: 430, y: 150)
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(cursor: gap, activeFrames: active),
            "Empty gap between island surfaces must stay click-through (the window keeps ignoring the mouse there)."
        )

        for surface in [island, wing, answer] {
            XCTAssertFalse(
                IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                    cursor: NSPoint(x: surface.midX, y: surface.midY),
                    activeFrames: active
                ),
                "Cursor over a rendered surface (\(surface)) must claim mouse events."
            )
        }

        // Nothing rendered (idle) → the window ignores the mouse everywhere.
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: NSPoint(x: island.midX, y: island.midY),
                activeFrames: []
            ),
            "With no active surfaces the window must be fully click-through."
        )
    }

    func test_agentAnswerHitSize_tracksRenderedCardHeight_notFixedReservation() {
        // The answer hit-zone must match the ACTUAL rendered card height, not a
        // fixed reservation. An over-tall zone below a short answer ate clicks
        // meant for windows under the screenSaver-level island — e.g. a system
        // "OK" dialog the agent triggered sat in the empty band below the card.
        let width = IslandFrameLayout.agentAnswerPanelWidth

        XCTAssertEqual(
            IslandPanelMouseEventPolicy.agentAnswerHitSize(visible: true, contentHeight: 96, width: width),
            CGSize(width: width, height: 96),
            "Hit-zone height must equal the measured card height, not a fixed constant."
        )
        XCTAssertEqual(
            IslandPanelMouseEventPolicy.agentAnswerHitSize(visible: false, contentHeight: 96, width: width),
            .zero,
            "No answer panel → no hit-zone."
        )
        XCTAssertEqual(
            IslandPanelMouseEventPolicy.agentAnswerHitSize(visible: true, contentHeight: 0, width: width),
            .zero,
            "Before the card is measured the zone stays empty (no premature dead zone)."
        )
    }

    func test_reservedZonesClaimedOnlyWhenRendered_agentNotification() {
        // Routing lists only RENDERED surfaces. A point in the reserved agent
        // region or the notification band is
        // claimed ONLY while that surface is actually present — never via a
        // coarse bounding union of the whole reserved window.
        let compactFrame = NSRect(x: 100, y: 300, width: 312, height: 38)
        let wing = NSRect(x: 412, y: 300, width: 40, height: 38)
        let answer = NSRect(x: 100, y: 100, width: 312, height: 180)
        let leftNotificationFrame = NSRect(x: -200, y: 300, width: 300, height: 38)

        // Active agent: only rendered surfaces listed. The far corner of the
        // reserved region (over no content) must stay click-through.
        let reservedCorner = NSPoint(x: 451, y: 101)
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: reservedCorner,
                activeFrames: [compactFrame, wing, answer]
            ),
            "Reserved agent zone with no rendered content must be click-through."
        )

        // Notification pill zone: claimed only while listed.
        let pillPoint = NSPoint(x: leftNotificationFrame.midX, y: leftNotificationFrame.midY)
        XCTAssertTrue(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(cursor: pillPoint, activeFrames: [compactFrame]),
            "Empty notification zone is click-through when no pill is present."
        )
        XCTAssertFalse(
            IslandPanelMouseEventPolicy.shouldIgnoreMouseEvents(
                cursor: pillPoint,
                activeFrames: [compactFrame, leftNotificationFrame]
            ),
            "Notification pill zone must be mouse-active while a pill is present."
        )
    }

    func test_panelHitTestSizeFollowsHoverState() {
        let compactSize = CGSize(width: 312, height: 38)
        let expandedSize = CGSize(width: 312, height: 192)

        XCTAssertEqual(
            IslandPanelFramePolicy.hitTestSize(
                compactSize: compactSize,
                expandedSize: expandedSize,
                acceptsExpandedHitTesting: false
            ),
            compactSize
        )
        XCTAssertEqual(
            IslandPanelFramePolicy.hitTestSize(
                compactSize: compactSize,
                expandedSize: expandedSize,
                acceptsExpandedHitTesting: true
            ),
            expandedSize
        )
    }

    func test_syntheticNotchWidth_isTunablePositiveConstant() {
        // Used on non-notched screens as a visual placeholder in the
        // middle of the pill — keeps the orb-left / trigger-right design
        // language consistent on external monitors.
        XCTAssertGreaterThan(IslandFrameLayout.syntheticNotchWidth, 80)
        XCTAssertLessThan(IslandFrameLayout.syntheticNotchWidth, 280)
    }

    func test_cameraShapeKeepsSquareTopAndSubtleBottomCorners() {
        XCTAssertEqual(IslandFrameLayout.cameraTopCornerRadius, 0)
        XCTAssertEqual(
            IslandFrameLayout.cameraCornerRenderer,
            .systemContinuousUnevenRectangle
        )

        let bottomRadius = IslandFrameLayout.cameraBottomCornerRadius(compactHeight: 38)

        XCTAssertEqual(bottomRadius, 10, accuracy: 0.001)
        XCTAssertLessThan(bottomRadius, 38 / 2)
    }

    func test_cameraShapeSquaresBottomCornersWhileMeetingSuggestionIsAttached() {
        XCTAssertEqual(
            IslandFrameLayout.cameraBottomCornerRadius(
                compactHeight: 38,
                meetingSuggestionActive: true
            ),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            IslandFrameLayout.cameraBottomCornerRadius(
                compactHeight: 38,
                meetingSuggestionActive: false
            ),
            IslandFrameLayout.cameraBottomCornerRadius(compactHeight: 38),
            accuracy: 0.001
        )
    }

    // MARK: - menuBarHeight helper

    func test_menuBarHeight_isDifferenceBetweenFrameAndVisibleFrame() {
        let frame = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let visible = NSRect(x: 0, y: 76, width: 1512, height: 868)
        XCTAssertEqual(
            IslandFrameLayout.menuBarHeight(frame: frame, visibleFrame: visible),
            38,
            accuracy: 0.001
        )
    }

    func test_menuBarHeight_externalMonitor_is24() {
        let frame = NSRect(x: 0, y: 0, width: 1920, height: 1224)
        let visible = NSRect(x: 0, y: 0, width: 1920, height: 1200)
        XCTAssertEqual(
            IslandFrameLayout.menuBarHeight(frame: frame, visibleFrame: visible),
            24,
            accuracy: 0.001
        )
    }

    // MARK: - compactHeight clamping

    func test_compactHeight_notchedMBP_38ptMenuBar_returns38() {
        XCTAssertEqual(
            IslandFrameLayout.compactHeight(menuBarHeight: 38),
            38,
            accuracy: 0.001
        )
    }

    func test_compactHeight_externalMonitor_24ptMenuBar_returns24() {
        XCTAssertEqual(
            IslandFrameLayout.compactHeight(menuBarHeight: 24),
            24,
            accuracy: 0.001
        )
    }

    func test_compactHeight_clampsLowerBoundTo24() {
        XCTAssertEqual(
            IslandFrameLayout.compactHeight(menuBarHeight: 20),
            24,
            accuracy: 0.001
        )
    }

    func test_compactHeight_clampsUpperBoundTo44() {
        XCTAssertEqual(
            IslandFrameLayout.compactHeight(menuBarHeight: 60),
            44,
            accuracy: 0.001
        )
    }

    func test_compactHeight_unknownMenuBar_returns32Default() {
        XCTAssertEqual(
            IslandFrameLayout.compactHeight(menuBarHeight: 0),
            32,
            accuracy: 0.001
        )
    }

    // MARK: - hasNotch helper

    func test_hasNotch_zeroSafeAreaIsFalse() {
        XCTAssertFalse(IslandFrameLayout.hasNotch(safeAreaTopInset: 0))
    }

    func test_hasNotch_positiveSafeAreaIsTrue() {
        XCTAssertTrue(IslandFrameLayout.hasNotch(safeAreaTopInset: 38))
    }

    // MARK: - Test fixtures: notched MBP geometry

    /// Notched M1 14" MBP layout used across pill-frame tests. Notch
    /// cutout is from x=670 to x=842 (width 172, height 38).
    private static let notchedFrame = NSRect(x: 0, y: 0, width: 1512, height: 982)
    private static let notchedVisible = NSRect(x: 0, y: 76, width: 1512, height: 868)
    private static let notchedAuxLeft = NSRect(x: 0, y: 944, width: 670, height: 38)
    private static let notchedAuxRight = NSRect(x: 842, y: 944, width: 670, height: 38)
    private static let notchedSafeAreaTop: CGFloat = 38

    /// Non-notched external monitor (no aux areas, no safe-area inset).
    private static let externalFrame = NSRect(x: 0, y: 0, width: 1920, height: 1200)
    private static let externalVisible = NSRect(x: 0, y: 0, width: 1920, height: 1176)
    // menuBarHeight = 24 on external monitor

    // MARK: - Compact frame placement on a notched screen

    func test_compactFrame_notchedScreen_pillWrapsTheNotch() {
        // Pill must straddle the notch: left panel sits at
        // auxLeft.maxX - leftSideWidth, right panel ends at
        // auxRight.minX + rightSideWidth. Notch is in the middle.
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )

        let leftWidth = IslandFrameLayout.leftSideWidth
        let rightWidth = IslandFrameLayout.rightSideWidth
        let notchMinX = Self.notchedAuxLeft.maxX  // 670
        let notchMaxX = Self.notchedAuxRight.minX // 842

        XCTAssertEqual(pill.minX, notchMinX - leftWidth, accuracy: 0.5,
                       "pill.minX must equal notch.minX - leftSideWidth")
        XCTAssertEqual(pill.maxX, notchMaxX + rightWidth, accuracy: 0.5,
                       "pill.maxX must equal notch.maxX + rightSideWidth")
    }

    func test_compactFrame_notchedScreen_topEdgeFlushWithScreenTop() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        // Top edge of pill flush with top of screen (= top of notch).
        XCTAssertEqual(pill.maxY, Self.notchedFrame.maxY, accuracy: 0.5)
    }

    func test_compactFrame_notchedScreen_heightEqualsNotchHeight() {
        // Compact pill height = menu-bar / notch height (clamped to
        // [24, 44]). 38pt menu bar is within range, so pill height = 38.
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        XCTAssertEqual(pill.height, 38, accuracy: 0.5)
        // Bottom edge of compact pill = top of visibleFrame (below notch line).
        XCTAssertEqual(pill.minY, Self.notchedVisible.maxY, accuracy: 0.5)
    }

    func test_compactFrame_realNotchUsesSafeAreaHeightWhenMenuBarHeightDiffers() {
        let frame = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let visible = NSRect(x: 0, y: 94, width: 1728, height: 990)
        let safeAreaTop: CGFloat = 32
        let auxLeft = NSRect(x: 0, y: 1085, width: 771, height: 32)
        let auxRight = NSRect(x: 956, y: 1085, width: 772, height: 32)

        let pill = IslandFrameLayout.islandFrame(
            frame: frame,
            visibleFrame: visible,
            safeAreaTopInset: safeAreaTop,
            auxiliaryTopLeftArea: auxLeft,
            auxiliaryTopRightArea: auxRight
        )

        XCTAssertEqual(pill.height, safeAreaTop, accuracy: 0.5)
        XCTAssertEqual(pill.minY, auxLeft.minY, accuracy: 0.5)
        XCTAssertNotEqual(pill.minY, visible.maxY, accuracy: 0.5)
    }

    func test_compactFrame_notchedScreen_widthEqualsLeftPlusNotchPlusRight() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        let notchWidth = Self.notchedAuxRight.minX - Self.notchedAuxLeft.maxX // 172
        let expectedWidth =
            IslandFrameLayout.leftSideWidth + notchWidth + IslandFrameLayout.rightSideWidth
        XCTAssertEqual(pill.width, expectedWidth, accuracy: 0.5)
    }

    // MARK: - Compact frame placement on a non-notched screen

    func test_compactFrame_externalScreen_isTopCentered() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.externalFrame,
            visibleFrame: Self.externalVisible,
            safeAreaTopInset: 0,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil
        )
        XCTAssertEqual(pill.midX, Self.externalFrame.midX, accuracy: 0.5)
    }

    func test_compactFrame_externalScreen_widthUsesSyntheticNotch() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.externalFrame,
            visibleFrame: Self.externalVisible,
            safeAreaTopInset: 0,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil
        )
        let expectedWidth =
            IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth
        XCTAssertEqual(pill.width, expectedWidth, accuracy: 0.5)
    }

    func test_compactFrame_externalScreen_topEdgeFlushWithScreenTop() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.externalFrame,
            visibleFrame: Self.externalVisible,
            safeAreaTopInset: 0,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil
        )
        XCTAssertEqual(pill.maxY, Self.externalFrame.maxY, accuracy: 0.5)
        XCTAssertEqual(pill.height, 24, accuracy: 0.5) // = menuBarHeight
    }

    // MARK: - Defensive: notched safe area but one aux rect missing

    func test_compactFrame_notchedSafeAreaButAuxLeftMissing_fallsBackToCenteredLayout() {
        // safeAreaInsets.top > 0 but auxLeft is nil — defensive path,
        // fall back to centered (synthetic notch) layout instead of
        // crashing or producing an invalid frame.
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        XCTAssertEqual(pill.midX, Self.notchedFrame.midX, accuracy: 0.5)
        let expectedWidth =
            IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth
        XCTAssertEqual(pill.width, expectedWidth, accuracy: 0.5)
    }

    func test_compactFrame_notchedSafeAreaButAuxRightMissing_fallsBackToCenteredLayout() {
        let pill = IslandFrameLayout.islandFrame(
            frame: Self.notchedFrame,
            visibleFrame: Self.notchedVisible,
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: nil
        )
        XCTAssertEqual(pill.midX, Self.notchedFrame.midX, accuracy: 0.5)
        let expectedWidth =
            IslandFrameLayout.leftSideWidth
            + IslandFrameLayout.syntheticNotchWidth
            + IslandFrameLayout.rightSideWidth
        XCTAssertEqual(pill.width, expectedWidth, accuracy: 0.5)
    }

    // MARK: - Notch metrics helper

    func test_notchMetrics_notchedScreen_returnsActualNotchRange() {
        let metrics = IslandFrameLayout.notchMetrics(
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: Self.notchedAuxLeft,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        XCTAssertEqual(metrics.width, 172, accuracy: 0.5,
                       "Notch width = auxRight.minX - auxLeft.maxX")
        XCTAssertTrue(metrics.isRealNotch)
    }

    func test_notchMetrics_externalScreen_returnsSyntheticPlaceholder() {
        let metrics = IslandFrameLayout.notchMetrics(
            safeAreaTopInset: 0,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: nil
        )
        XCTAssertEqual(metrics.width, IslandFrameLayout.syntheticNotchWidth, accuracy: 0.5)
        XCTAssertFalse(metrics.isRealNotch)
    }

    func test_notchMetrics_safeAreaButMissingAuxLeft_returnsSyntheticPlaceholder() {
        let metrics = IslandFrameLayout.notchMetrics(
            safeAreaTopInset: Self.notchedSafeAreaTop,
            auxiliaryTopLeftArea: nil,
            auxiliaryTopRightArea: Self.notchedAuxRight
        )
        XCTAssertEqual(metrics.width, IslandFrameLayout.syntheticNotchWidth, accuracy: 0.5)
        XCTAssertFalse(metrics.isRealNotch)
    }

    // MARK: - Adaptive wing width

    func test_adaptiveWingWidth_clampsUpToFloor() {
        XCTAssertEqual(
            IslandFrameLayout.adaptiveWingWidth(measuredContentWidth: 30, cap: 260),
            IslandFrameLayout.adaptiveWingFloor,
            accuracy: 0.001
        )
    }

    func test_adaptiveWingWidth_clampsDownToCap() {
        XCTAssertEqual(
            IslandFrameLayout.adaptiveWingWidth(measuredContentWidth: 999, cap: 260),
            260,
            accuracy: 0.001
        )
    }

    func test_adaptiveWingWidth_passesThroughBetweenFloorAndCap() {
        XCTAssertEqual(
            IslandFrameLayout.adaptiveWingWidth(measuredContentWidth: 150, cap: 260),
            150,
            accuracy: 0.001
        )
    }

    func test_adaptiveWingFloor_keepsContentSizedFacesCompact() {
        XCTAssertGreaterThan(IslandFrameLayout.adaptiveWingFloor, 0)
        XCTAssertLessThan(IslandFrameLayout.adaptiveWingFloor, 96)
    }
}

final class IslandAgentComposerOutsideClickPolicyTests: XCTestCase {
    func test_clickOutsideVisibleComposer_cancels() {
        XCTAssertTrue(
            IslandAgentComposerOutsideClickPolicy.shouldCancel(
                composerVisible: true,
                clickInComposerPanel: false
            ),
            "Any click outside the dedicated composer panel means the user left composing."
        )
    }

    func test_clickInsideVisibleComposer_doesNotCancel() {
        XCTAssertFalse(
            IslandAgentComposerOutsideClickPolicy.shouldCancel(
                composerVisible: true,
                clickInComposerPanel: true
            ),
            "Clicks inside the dedicated input panel must keep the caret alive."
        )
    }

    func test_clickWhileComposerHidden_doesNotCancel() {
        XCTAssertFalse(
            IslandAgentComposerOutsideClickPolicy.shouldCancel(
                composerVisible: false,
                clickInComposerPanel: false
            ),
            "No composing field is up — a click cancels nothing."
        )
    }
}

final class IslandAgentComposerArchitectureTests: XCTestCase {
    func test_agentComposingUsesDedicatedComposerPanelInsteadOfRetypingIslandPanel() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let islandPanelSource = try String(
            contentsOf: root.appendingPathComponent("Sources/Sidekey/DynamicIsland/IslandPanel.swift"),
            encoding: .utf8
        )
        let composerPanelSource = try String(
            contentsOf: root.appendingPathComponent("Sources/Sidekey/DynamicIsland/IslandAgentComposerPanel.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(
            islandPanelSource.contains("IslandAgentComposerPanel"),
            "Agent text entry should live in a dedicated key-capable composer panel."
        )
        XCTAssertTrue(
            composerPanelSource.contains(".nonactivatingPanel"),
            "The dedicated composer panel must be non-activating so it can overlay sibling fullscreen Spaces."
        )
        XCTAssertFalse(
            composerPanelSource.contains("NSApp.activate(ignoringOtherApps: true)"),
            "The fullscreen composer overlay must not activate Whytap or pull focus into another Space."
        )
        XCTAssertFalse(
            islandPanelSource.contains("styleMask.remove(.nonactivatingPanel)"),
            "The island overlay should stay non-activating instead of being retyped at runtime."
        )
        XCTAssertFalse(
            islandPanelSource.contains("firstTextInputView"),
            "The island overlay should not walk SwiftUI's hosted view tree to steal a TextField responder."
        )
    }
}
