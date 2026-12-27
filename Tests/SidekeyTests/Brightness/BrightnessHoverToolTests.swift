import AppKit
import CoreGraphics
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class BrightnessHoverToolTests: XCTestCase {
    // MARK: Catalog

    func testBrightnessIsAnInlinePanelOfferedOnlyFromTheCatalog() {
        let info = HoverToolRegistry.info(for: .brightness)
        XCTAssertEqual(info.title, "Display")
        XCTAssertEqual(info.kind, .inlinePanel)
        XCTAssertEqual(HoverSlotRouter.effect(for: .brightness), .openPanel(.brightness))
        XCTAssertTrue(HoverSlotRouter.effect(for: .brightness).requiresExpansion)
        XCTAssertFalse(HoverLayoutStore.defaultSlots.contains(.brightness),
                       "Existing layouts do not change; the user adds Brightness from Toolbox or search.")
    }

    func testSearchFindsBrightnessByItsOwnWordsInBothLanguages() {
        for query in ["brightness", "display", "яркость", "vivid", "xdr"] {
            XCTAssertEqual(IslandHoverToolSearch.results(for: query).first, .brightness, query)
        }
    }

    func testCapsuleTitleFitsOneLineOfTheNarrowestCapsule() {
        // 310 pt island: the text column is the capsule minus 6 pt padding on both sides,
        // the icon disk and 5 pt spacing. A longer single word breaks mid-word ("Brightne" / "ss").
        let column = IslandHoverControlsLayout.tileWidth(panelWidth: 310) - 12 - IslandHoverPanelControl.iconSize - 5
        let title = HoverToolRegistry.info(for: .brightness).title
        let width = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
        ]).size().width
        XCTAssertLessThanOrEqual(width, column, title)
    }

    func testCapsuleStatusShowsTheLevelOrExtra() {
        func status(_ brightness: HoverBrightnessStatus?) -> String? {
            HoverToolPresentation.resolve(tool: .brightness, mode: .smart, inputLanguage: nil, outputLanguage: nil,
                                          meetingRecordingActive: false, brightness: brightness).status
        }
        XCTAssertEqual(status(.level(0.42)), "42%")
        XCTAssertEqual(status(.level(1.7)), "100%")
        XCTAssertEqual(status(.level(.nan)), "0%")
        XCTAssertEqual(status(.extra), "Extra")
        XCTAssertNil(status(nil), "An unreadable display shows no invented level.")
    }

    // MARK: Island

    func testStripUsesItsOwnHeightEvenAfterATallCommand() {
        let previous = EdgeContentHeight(mode: .monitor, height: 340)
        XCTAssertEqual(IslandView.hoverPanelHeight(for: .brightness, measured: previous), 96)
        XCTAssertEqual(IslandDropModeControl.detachedPanelGap + IslandBrightnessStrip.contentHeight, 96)
    }

    func testHeldZoneIsReleasedOnlyOverTheDrawersFinalFrame() {
        // While the drawer shrinks to the strip, its animated frame still covers the held
        // zone; releasing there closed the drawer under a pointer moving up from the third row.
        let strip = IslandBrightnessStrip.contentHeight
        XCTAssertTrue(IslandView.releasesHeldHoverZone(pointerY: 0, drawerHeight: strip))
        XCTAssertTrue(IslandView.releasesHeldHoverZone(pointerY: strip, drawerHeight: strip))
        XCTAssertFalse(IslandView.releasesHeldHoverZone(pointerY: strip + 1, drawerHeight: strip))
        XCTAssertFalse(IslandView.releasesHeldHoverZone(pointerY: 194, drawerHeight: strip),
                       "The third row's pointer is still in the held zone.")
    }

    func testStripTakesKeyStatusForItsControls() {
        XCTAssertTrue(IslandHoverPanelMode.brightness.needsKeyboardFocus)
    }

    // MARK: Strip

    func testSliderMapsThePointerBetweenTheRoundedEnds() {
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: 12, width: 200), 0)
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: 188, width: 200), 1)
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: 100, width: 200), 0.5)
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: -10, width: 200), 0)
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: 300, width: 200), 1)
        XCTAssertEqual(BrightnessCapsuleSlider.level(atX: 10, width: 20), 0)
    }

    func testFillAlwaysKeepsItsRoundedLeadingCap() {
        XCTAssertEqual(BrightnessCapsuleSlider.fillWidth(level: 0, width: 200), 24)
        XCTAssertEqual(BrightnessCapsuleSlider.fillWidth(level: 0.5, width: 200), 112)
        XCTAssertEqual(BrightnessCapsuleSlider.fillWidth(level: 1, width: 200), 200)
        XCTAssertEqual(BrightnessCapsuleSlider.fillWidth(level: 2, width: 200), 200)
    }

    func testEveryStatusLineFitsTheNarrowestIsland() {
        let lineWidth = BrightnessStripLayout.width - 18
        let notices = [ScreenBrightnessController.writeFailedNotice,
                       ScreenBrightnessController.extraUnavailableNotice,
                       ScreenBrightnessController.otherAppNotice,
                       ScreenBrightnessController.coolingNotice,
                       ScreenBrightnessController.holdFailedNotice,
                       ScreenBrightnessController.holdCoolingNotice]
        for notice in notices {
            XCTAssertLessThanOrEqual(Self.width(notice, size: 10), lineWidth, notice)
        }
        XCTAssertLessThanOrEqual(Self.width(IslandBrightnessStrip.unavailableText, size: 11), lineWidth)
    }

    /// The real strip with fake hardware, laid out in an unordered offscreen window.
    func testStripFitsItsBandInEveryState() throws {
        for width in [CGFloat(310), 330, 500] {
            for state in StripState.allCases {
                let fixture = StripFixture(state: state, width: width)
                defer { fixture.close() }
                fixture.settle()
                // A 26 pt control group sits 5 pt above a 24 pt track with 4 pt breathing room.
                let expected: CGFloat = [.notice, .unavailable].contains(state) ? 88 : 63
                XCTAssertEqual(fixture.idealHeight, expected, accuracy: 0.5, "\(state) at \(width) pt")
                try saveProofImage(of: fixture.host, named: "brightness-\(state)-\(Int(width))")
            }
        }
    }

    func testKeyOpenedStripUsesTheBackButtonSpaceForTheSlider() throws {
        for state in [StripState.extraOn, .notice] {
            let fixture = StripFixture(state: state, width: 310, openedByKey: true)
            defer { fixture.close() }
            fixture.settle()
            let gap = CGRect(x: 9, y: fixture.top + 43, width: 8, height: 8)
            XCTAssertGreaterThan(try fixture.pixelCount(in: gap, near: .white), 50)
            let menu = StripFixture(state: state, width: 310)
            defer { menu.close() }
            menu.settle()
            XCTAssertLessThan(try menu.pixelCount(in: gap, near: .white), 50,
                              "Only the menu entry keeps its Back button")
            try saveProofImage(of: fixture.host, named: "brightness-key-\(state)-310")
        }
    }

    func testExtraWordAndSteadyLineAreVisibleOnlyWhenActiveOnEveryEdge() throws {
        let gold = NSColor(srgbRed: 1, green: 0.82, blue: 0.52, alpha: 1)
        for side in [IslandPosition.left, .right, .top, .bottom] {
            for state in [StripState.extraOn, .extraOff] {
                let fixture = StripFixture(state: state, width: 310, side: side)
                defer { fixture.close() }
                fixture.settle()
                XCTAssertFalse(fixture.window.isKeyWindow)
                let x: CGFloat = side == .right ? 63 : side.horizontal ? 228 : 197
                let letters = CGRect(x: x, y: fixture.top + 9, width: 50, height: 14)
                let line = CGRect(x: x + 13, y: fixture.top + 24, width: 24, height: 3)
                if state == .extraOn {
                    XCTAssertGreaterThan(try fixture.pixelCount(in: letters, near: gold), 8, "\(side)")
                    XCTAssertGreaterThan(try fixture.pixelCount(in: line, near: gold), 5, "\(side)")
                } else {
                    XCTAssertEqual(try fixture.pixelCount(in: letters.union(line), near: gold), 0)
                    XCTAssertGreaterThan(try fixture.pixelCount(in: letters, near: .white), 8)
                }
                let emptyX: CGFloat = side == .right ? 180 : 105
                let clear = CGRect(x: emptyX, y: fixture.top + 10, width: 20, height: 10)
                XCTAssertGreaterThan(try fixture.pixelCount(in: clear, near: .cyan), 180,
                                     "The desktop remains visible above the track")
                try saveProofImage(of: fixture.host, named: "edge-\(side)-\(state)")
            }
        }
    }

    func testExtraChangesTheLettersWithoutFillingItsTarget() throws {
        for isOn in [false, true] {
            func render(hovered: Bool = false, pressed: Bool = false, focused: Bool = false,
                        enabled: Bool = true) throws -> NSBitmapImageRep {
                let renderer = ImageRenderer(content: Text("Extra").modifier(BrightnessExtraAppearance(
                    isOn: isOn, hovered: hovered, pressed: pressed, focused: focused, enabled: enabled)))
                renderer.scale = 2
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                XCTAssertEqual(image.pixelsWide, 98)
                XCTAssertEqual(image.pixelsHigh, 48)
                return image
            }
            func letters(_ image: NSBitmapImageRep) throws -> NSColor {
                var strongest = NSColor.clear
                for y in 12..<36 {
                    for x in 12..<86 {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        if pixel.alphaComponent > strongest.alphaComponent { strongest = pixel }
                    }
                }
                return strongest
            }
            func ink(_ image: NSBitmapImageRep) throws -> CGFloat {
                var total: CGFloat = 0
                for y in 12..<36 {
                    for x in 12..<86 {
                        total += try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent
                    }
                }
                return total
            }
            let rest = try render()
            let hover = try render(hovered: true)
            let press = try render(hovered: true, pressed: true)
            let focus = try render(focused: true)
            let hoverFocus = try render(hovered: true, focused: true)
            let keyPress = try render(pressed: true, focused: true)
            let click = try render(hovered: true, pressed: true, focused: true)
            let disabled = try render(hovered: true, pressed: true, focused: true, enabled: false)
            for image in [rest, hover, press, focus, hoverFocus, keyPress, click, disabled] {
                // The button has no inner outline or plate, including when focus remains after a click.
                var border: CGFloat = 0
                for y in 0..<48 {
                    for x in 0..<98 where x < 6 || x >= 92 || y < 6 || y >= 46 {
                        border = max(border, try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent)
                    }
                }
                XCTAssertLessThan(border, 0.04)
                let line = try XCTUnwrap(image.colorAt(x: 49, y: 41))
                XCTAssertEqual(line.alphaComponent > (image === disabled ? 0.35 : 0.5), isOn)
            }
            let normal = try letters(rest)
            let highlighted = try letters(hover)
            if isOn {
                XCTAssertGreaterThan(highlighted.blueComponent, normal.blueComponent + 0.15)
            } else {
                XCTAssertLessThan(highlighted.redComponent, normal.redComponent - 0.15)
            }
            for image in [press, keyPress, click] {
                XCTAssertEqual(try letters(image).alphaComponent, 0.6, accuracy: 0.02)
            }
            XCTAssertGreaterThan(try ink(focus), try ink(rest))
            XCTAssertGreaterThan(try ink(hoverFocus), try ink(hover))
            let focused = try letters(focus)
            XCTAssertGreaterThan(abs(focused.blueComponent - normal.blueComponent)
                                 + abs(focused.redComponent - normal.redComponent), 0.1)
            let dimmed = try letters(disabled)
            XCTAssertEqual(dimmed.alphaComponent, 0.42, accuracy: 0.02)
            XCTAssertEqual(dimmed.redComponent, normal.redComponent, accuracy: 0.03)
            XCTAssertEqual(dimmed.blueComponent, normal.blueComponent, accuracy: 0.03)
            XCTAssertLessThan(try XCTUnwrap(disabled.colorAt(x: 1, y: 24)).alphaComponent, 0.04)
        }
    }

    func testExtraReceivesPressesAcrossItsWholeFrameWithoutMovingTheLock() throws {
        let fixture = StripFixture(state: .extraOff, width: 310)
        defer { fixture.close() }
        fixture.settle()
        let bridge = fixture.bridge, window = fixture.window
        let extra = IslandHoverHitTargetID(display: .extra)
        let hold = IslandHoverHitTargetID(display: .hold)
        let target = try XCTUnwrap(bridge.targetFrame(extra, in: window))
        let lock = try XCTUnwrap(bridge.targetFrame(hold, in: window))
        XCTAssertEqual(target.size, CGSize(width: 49, height: 24))
        XCTAssertEqual(lock.size, CGSize(width: 24, height: 24))
        for x in [target.minX + 1, target.maxX - 1] {
            for y in [target.minY + 1, target.maxY - 1] {
                let wasOn = fixture.controller.isExtraOn
                let point = CGPoint(x: x, y: y)
                XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: true))
                XCTAssertEqual(bridge.pressedID, extra)
                XCTAssertEqual(fixture.controller.isExtraOn, wasOn)
                bridge.mouseUp(at: point, in: window, allowed: true)
                fixture.settle()
                XCTAssertNil(bridge.pressedID)
                XCTAssertEqual(fixture.controller.isExtraOn, !wasOn)
                XCTAssertFalse(fixture.controller.isHoldingLevel)
                XCTAssertEqual(bridge.targetFrame(hold, in: window), lock)
                XCTAssertEqual(bridge.targetFrame(extra, in: window), target)
            }
        }
    }

    func testExtraAndHoldKeepTheirFirstMouseTargetsAndIndependentStates() throws {
        let fixture = StripFixture(state: .extraOff, width: 310)
        defer { fixture.close() }
        fixture.settle()
        func click(_ x: CGFloat) {
            let point = fixture.host.convert(CGPoint(x: x, y: fixture.top + 17), to: nil)
            XCTAssertTrue(fixture.bridge.mouseDown(at: point, in: fixture.window, allowed: true))
            fixture.bridge.mouseUp(at: point, in: fixture.window, allowed: true)
            fixture.settle()
        }
        click(222)
        XCTAssertTrue(fixture.controller.isExtraOn)
        click(182)
        XCTAssertTrue(fixture.controller.isHoldingLevel)
        XCTAssertTrue(fixture.controller.isExtraOn)
        click(244)
        XCTAssertFalse(fixture.controller.isExtraOn)
        XCTAssertTrue(fixture.controller.isHoldingLevel)
        click(182)
        XCTAssertFalse(fixture.controller.isHoldingLevel)
    }

    func testOnlyAShownStripPollsTheDisplay() {
        let fixture = StripFixture(state: .extraOff, width: 310)
        defer { fixture.close() }
        fixture.settle()
        XCTAssertTrue(fixture.controller.isPolling)

        fixture.removeStrip()
        XCTAssertFalse(fixture.controller.isPolling)
    }

    func testHoldButtonFirstMouseHonorsLocalAndInheritedDisabledState() {
        for (local, inherited) in [(true, true), (false, true), (true, false)] {
            let bridge = IslandHoverHitBridge()
            bridge.setEnabled(true)
            bridge.setSurface(.navigation)
            bridge.setContext("brightness")
            var activations = 0
            let host = NSHostingView(rootView:
                BrightnessHoldButton(isOn: false, isEnabled: local, action: { activations += 1 })
                    .disabled(!inherited)
                    .frame(width: 40, height: 40)
                    .environment(\.islandHoverNavigation, .init(bridge: bridge, context: "brightness"))
                    .islandHoverHitRegion(bridge: bridge, surface: .navigation))
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 40, height: 40),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            // The entire 24 pt target remains clickable, including all four clear corners.
            let points: [CGPoint] = [.init(x: 20, y: 20), .init(x: 9, y: 20),
                                     .init(x: 9, y: 9), .init(x: 31, y: 9),
                                     .init(x: 9, y: 31), .init(x: 31, y: 31)]
            for location in points {
                let point = host.convert(location, to: nil)
                XCTAssertEqual(bridge.mouseDown(at: point, in: window, allowed: true), local && inherited)
                bridge.mouseUp(at: point, in: window, allowed: true)
            }
            XCTAssertEqual(activations, local && inherited ? points.count : 0)
        }
    }

    func testHoldButtonLeavesBackgroundVisibleAroundEitherLock() throws {
        for isOn in [false, true] {
            let host = NSHostingView(rootView:
                BrightnessHoldButton(isOn: isOn, isEnabled: true, action: {})
                    .padding(8).background(Color(white: 0.11)))
            host.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let y = bitmap.pixelsHigh / 2
            let outside = try XCTUnwrap(bitmap.colorAt(x: Int(4 * scale), y: y))
            for x: CGFloat in [8, 10, 29, 31] {
                XCTAssertEqual(bitmap.colorAt(x: Int(x * scale), y: y), outside)
            }
        }
    }

    func testHoldFeedbackSurfaces() throws {
        for isOn in [false, true] {
            let icon = Image(systemName: isOn ? "lock.fill" : "lock.open").frame(width: 24, height: 24)
            var colors: [String: NSColor] = [:]
            for state in ["idle", "hover", "pressed", "focus", "hover-focus", "pressed-focus", "key-focus", "disabled"] {
                let enabled = state != "disabled"
                let pressed = state.hasPrefix("pressed") || state == "key-focus"
                let focused = state.hasSuffix("focus")
                let view = icon.modifier(BrightnessHoldAppearance(isOn: isOn,
                    hovered: state.hasPrefix("hover") || state.hasPrefix("pressed") || !enabled,
                    pressed: pressed || !enabled, focused: focused || !enabled, enabled: enabled))
                let renderer = ImageRenderer(content: view)
                // Every pixel must belong to the centered symbol, even when the lock has focus.
                let reference = ImageRenderer(content: icon
                    .font(.system(size: 11, weight: focused ? .heavy : .semibold))
                    .foregroundStyle(.white)
                    .opacity(!enabled ? 0.42 : pressed ? 0.6 : 1))
                renderer.scale = 2
                reference.scale = 2
                let actual = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                let expected = NSBitmapImageRep(cgImage: try XCTUnwrap(reference.cgImage))
                var difference: CGFloat = 0
                var strongest = NSColor.clear
                for y in 0..<48 {
                    for x in 0..<48 {
                        let pixel = try XCTUnwrap(actual.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        let mask = try XCTUnwrap(expected.colorAt(x: x, y: y))
                        difference = max(difference, abs(pixel.alphaComponent - mask.alphaComponent))
                        if pixel.alphaComponent > strongest.alphaComponent { strongest = pixel }
                    }
                }
                XCTAssertLessThan(difference, 0.02, "Hold \(isOn), \(state)")
                colors[state] = strongest
                let host = NSHostingView(rootView: view.padding(8).background(Color(white: 0.11)))
                host.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
                host.layoutSubtreeIfNeeded()
                try saveProofImage(of: host, named: "hold-\(isOn ? "on" : "off")-\(state)")
            }
            let rest = try XCTUnwrap(colors["idle"])
            if isOn {
                XCTAssertGreaterThan(rest.blueComponent, rest.redComponent + 0.25)
                XCTAssertGreaterThan(rest.greenComponent, rest.redComponent)
            } else {
                XCTAssertEqual(rest.redComponent, 1, accuracy: 0.02)
                XCTAssertEqual(rest.greenComponent, 1, accuracy: 0.02)
            }
            XCTAssertEqual(rest.blueComponent, 1, accuracy: 0.02)
            for key in ["hover", "hover-focus"] {
                XCTAssertLessThan(try XCTUnwrap(colors[key]).redComponent, rest.redComponent - 0.12)
            }
            XCTAssertEqual(try XCTUnwrap(colors["disabled"]).redComponent, rest.redComponent, accuracy: 0.02)
        }
    }

    // MARK: Settings

    func testSettingsPaneReadsTheDisplayWithoutPolling() {
        let fixture = SettingsPaneFixture(state: .extraOff, prepared: false)
        defer { fixture.close() }
        XCTAssertFalse(fixture.controller.supportsExtra, "Nothing has read the display yet.")

        fixture.settle()

        XCTAssertTrue(fixture.controller.supportsExtra, "Opening the pane offers Extra without the island.")
        XCTAssertFalse(fixture.controller.isPolling,
                       "Closing the Settings window may skip onDisappear, so the pane starts no timer.")
    }

    func testSettingsPaneRetriesARefusedBrightnessKeyTap() {
        let fixture = SettingsPaneFixture(state: .extraOff, keys: .refused)
        defer { fixture.close() }
        XCTAssertFalse(fixture.keys.isListening)
        fixture.tap.accepts = true

        fixture.settle()

        XCTAssertTrue(fixture.keys.isListening,
                      "Accessibility allowed after the refusal takes effect when Settings shows the switch.")
    }

    /// The real pane with fake hardware, rendered in an unordered offscreen window.
    func testSettingsPaneRemainsReachableInTheToolViewportInEveryState() throws {
        for state in StripState.allCases {
            for keys in PaneKeys.allCases {
                let fixture = SettingsPaneFixture(state: state, keys: keys)
                defer { fixture.close() }
                fixture.settle()
                XCTAssertLessThanOrEqual(fixture.idealHeight, SettingsPaneFixture.availableHeight,
                                         "\(state), keys \(keys)")
                try saveProofImage(of: fixture.host, named: "settings-display-\(state)-keys-\(keys)-top")
                let scroll = try XCTUnwrap(fixture.scrollView)
                let document = try XCTUnwrap(scroll.documentView)
                let clip = scroll.contentView
                XCTAssertGreaterThan(document.frame.height, clip.bounds.height,
                                     "The minimum-height tool content must scroll in a short viewport.")
                clip.scroll(to: NSPoint(x: document.bounds.minX,
                                        y: max(document.bounds.minY, document.bounds.maxY - clip.bounds.height)))
                scroll.reflectScrolledClipView(clip)
                fixture.settle()
                XCTAssertGreaterThan(clip.bounds.minY, document.bounds.minY,
                                     "The viewport must actually move, rather than clipping a tall notice.")
                XCTAssertGreaterThanOrEqual(document.visibleRect.maxY, document.bounds.maxY - 1,
                                             "The bottom controls and notice remain reachable.")
                try saveProofImage(of: fixture.host, named: "settings-display-\(state)-keys-\(keys)-bottom")
            }
        }
    }

    private static func width(_ text: String, size: CGFloat) -> CGFloat {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
        ]).size().width
    }
}

private enum StripState: String, CaseIterable {
    case extraOff, extraOn, holdOn, noExtra, unavailable, notice

    @MainActor
    func makeController() -> ScreenBrightnessController {
        let device = StaticBrightnessDevice(
            headroom: self == .noExtra ? 1 : 16,
            level: self == .unavailable ? nil : 0.62,
            canWrite: self != .notice)
        return ScreenBrightnessController(device: device, selectedDisplayID: { 1 }, observeSystem: false,
                                          extraAllowed: { true }, isDisplayAwake: { _ in true })
    }

    @MainActor
    func prepare(_ controller: ScreenBrightnessController) {
        controller.refresh()
        switch self {
        case .extraOn: controller.setExtra(true)
        case .holdOn: controller.setHoldingLevel(true)
        case .notice: controller.setLevel(0.3)
        default: break
        }
    }
}

/// Saved only when EXODIA_BRIGHTNESS_PROOF_DIR names a folder.
@MainActor
private func saveProofImage(of host: NSView, named name: String) throws {
    guard let output = ProcessInfo.processInfo.environment["EXODIA_BRIGHTNESS_PROOF_DIR"] else { return }
    let directory = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: directory.appendingPathComponent(name + ".png"))
}

/// No real backlight, overlay or input events.
@MainActor
private final class StripFixture {
    let controller: ScreenBrightnessController
    let window: NSWindow
    let host: NSHostingView<AnyView>

    let bridge = IslandHoverHitBridge()
    var top: CGFloat { (host.bounds.height - idealHeight) / 2 }

    init(state: StripState, width: CGFloat, openedByKey: Bool = false, side: IslandPosition = .left) {
        bridge.setEnabled(true)
        bridge.setSurface(.navigation)
        bridge.setContext("brightness")
        let controller = state.makeController()
        self.controller = controller
        state.prepare(controller)

        window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: width,
                                              height: IslandBrightnessStrip.contentHeight),
                          styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        host = NSHostingView(rootView: AnyView(
            IslandBrightnessStrip(controller: controller, onBack: {})
                .environment(\.brightnessOpenedByKey, openedByKey)
                .environment(\.islandHoverNavigation, .init(bridge: bridge, context: "brightness"))
                .islandHoverHitRegion(bridge: bridge, surface: .navigation)
                .frame(width: width)
                .islandHoverGlassSurface(reportingDrawerTo: bridge)
                .environment(\.brightnessEdgeSide, side)
                .background(Color(cgColor: NSColor.cyan.cgColor))
                .environment(\.colorScheme, .dark)))
        // Default sizing options keep fittingSize at the strip's ideal size (with none it is zero);
        // the drawer gives the strip exactly its content height.
        host.frame = CGRect(x: 0, y: 0, width: width, height: IslandBrightnessStrip.contentHeight)
        window.contentView = host
    }

    /// The strip's own height, independent of the frame the drawer gives it.
    var idealHeight: CGFloat { host.fittingSize.height }

    func settle() {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        host.layoutSubtreeIfNeeded()
    }

    /// Rendered pixels within `rect` (points, top-left origin) close to `color` in sRGB.
    func pixelCount(in rect: CGRect, near color: NSColor) throws -> Int {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let target = try XCTUnwrap(color.usingColorSpace(.sRGB))
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        var count = 0
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let distance = abs(pixel.redComponent - target.redComponent)
                    + abs(pixel.greenComponent - target.greenComponent)
                    + abs(pixel.blueComponent - target.blueComponent)
                if distance < 0.15 { count += 1 }
            }
        }
        return count
    }

    func removeStrip() {
        host.rootView = AnyView(EmptyView())
        settle()
    }

    func close() {
        removeStrip()
        controller.shutdown()
        window.contentView = nil
        window.close()
    }
}

/// Brightness keys as the Settings pane finds them: off, listening, or refused by macOS.
private enum PaneKeys: String, CaseIterable {
    case off, on, refused
}

/// Settings -> Toolbox -> Display with fake hardware and a fake key tap, in an unordered
/// offscreen window.
@MainActor
private final class SettingsPaneFixture {
    /// The Toolbox action pane is 300 pt wide with 16 pt padding.
    static let width: CGFloat = 268
    /// At the Toolbox row's 300 pt minimum height: the 13 pt ACTION label, 10 pt spacing and 32 pt
    /// padding leave 245 pt, and the tool header, its divider and their spacing take 57 pt.
    static let availableHeight: CGFloat = 188

    let controller: ScreenBrightnessController
    let tap = FakeKeyTap()
    let keys: BrightnessKeys
    let window: NSWindow
    let host: NSHostingView<AnyView>
    private let suite = "BrightnessHoverToolTests-\(UUID().uuidString)"

    init(state: StripState, keys keysState: PaneKeys = .off, prepared: Bool = true) {
        controller = state.makeController()
        if prepared { state.prepare(controller) }
        keys = BrightnessKeys(defaults: UserDefaults(suiteName: suite)!, controller: controller, tap: tap)
        keys.start(showStrip: {})
        if keysState != .off {
            tap.accepts = keysState == .on
            keys.setEnabled(true)
        }
        let size = CGSize(width: Self.width, height: Self.availableHeight)
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                          styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let displayController = controller
        let brightnessKeys = keys
        host = NSHostingView(rootView: AnyView(
            ToolboxToolViewport {
                DisplayBrightnessSettings(controller: displayController, keys: brightnessKeys)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
                .frame(width: Self.width, height: Self.availableHeight)
                .background(Color(white: 0.13))
                .environment(\.colorScheme, .dark)))
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
    }

    /// The visible tool viewport remains bounded while its document can scroll.
    var idealHeight: CGFloat { host.fittingSize.height }

    var scrollView: NSScrollView? {
        func find(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = find(in: child) { return scroll }
            }
            return nil
        }
        return find(in: host)
    }

    func settle() {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        host.rootView = AnyView(EmptyView())
        settle()
        keys.stop()
        controller.shutdown()
        window.contentView = nil
        window.close()
        UserDefaults().removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class StaticBrightnessDevice: ScreenBrightnessDevice {
    private let headroom: Double
    private var level: Double?
    private let canWrite: Bool

    init(headroom: Double, level: Double?, canWrite: Bool) {
        self.headroom = headroom
        self.level = level
        self.canWrite = canWrite
    }

    func displays() -> [ScreenBrightnessDisplay] { [ScreenBrightnessDisplay(id: 1, potentialHeadroom: headroom)] }

    func read(_ id: CGDirectDisplayID) -> Double? { level }

    func write(_ next: Double, to id: CGDirectDisplayID) -> Bool {
        guard canWrite, level != nil else { return false }
        level = next
        return true
    }

    func makeBoost(for id: CGDirectDisplayID, onEnd: @escaping (BrightnessBoostEnd) -> Void) -> BrightnessBoost? {
        NoBoost()
    }
}

@MainActor
private final class NoBoost: BrightnessBoost {
    func refresh() {}
    func close() {}
}
