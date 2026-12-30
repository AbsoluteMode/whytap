import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Native controls, no ordered window, real first-responder commands and
/// fake update/meeting actions. A closed drawer grants no tool clicks.
@MainActor
final class IslandCompactControlsTests: XCTestCase {
    private func panel<Content: View>(_ view: Content, width: CGFloat = 328, height: CGFloat = 145) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.frame(width: width, height: height))
        host.sizingOptions = []
        panel.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        settle(panel)
        return panel
    }

    private func settle(_ panel: NSPanel) {
        for _ in 0..<3 {
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testShortComposerContainsEntireLineAndAccessiblePlaceholder() throws {
        let composer = IslandAgentComposerPanel()
        let text = composer.composerTextViewForTesting
        let label = composer.composerPlaceholderForTesting
        for height: CGFloat in [24, 27.5, 32, 36] {
            composer.layoutForTesting(width: 240, height: height)
            XCTAssertEqual(text.accessibilityLabel(), label.stringValue)
            XCTAssertEqual(text.accessibilityPlaceholderValue(), label.stringValue)
            XCTAssertGreaterThanOrEqual(label.frame.height, label.intrinsicContentSize.height)
            text.string = "AgpqЙЁруцg"
            let container = try XCTUnwrap(text.textContainer)
            let manager = try XCTUnwrap(text.layoutManager)
            manager.ensureLayout(for: container)
            let line = manager.usedRect(for: container).offsetBy(dx: 0, dy: text.textContainerOrigin.y)
            XCTAssertGreaterThanOrEqual(line.minY, text.visibleRect.minY)
            XCTAssertLessThanOrEqual(line.maxY, text.visibleRect.maxY)
        }
    }

    func testUpdateAndRestartFromClosedDrawerUseMeasuredControlsOnly() throws {
        for side in [IslandPosition.left, .right, .top, .bottom] {
            try checkUpdateControls(on: side)
        }
    }

    private func checkUpdateControls(on side: IslandPosition) throws {
        let anchor = EdgeAnchor(side: side, fraction: 0.47)
        for stage in [IslandUpdateAvailablePillStage.available, .readyToInstall] {
            let bridge = IslandHoverHitBridge()
            bridge.setEnabled(false)
            bridge.setContext("fixture")
            var calls = [IslandHoverHitTargetID.UpdateAction]()
            let geometry = IslandUpdateGeometry(stage: stage, mirrored: stage == .available ? anchor.opensRight : side == .left)
            let presentation = EdgePresentation(fan: nil, showsIsland: true, wide: false,
                                                leading: anchor.opensRight, update: geometry)
            let row = presentation.row(in: CGRect(x: 50, y: 42, width: 328, height: 38))
            let pill = IslandUpdateAvailablePill(displayVersion: "1", geometry: geometry,
                onDownload: { calls.append(.download) }, onSkip: { calls.append(.skip) },
                onInstall: { calls.append(.install) }, onLater: { calls.append(.later) },
                restartDeferralReason: nil, hitBridge: bridge)
            let window = panel(pill.environment(\.islandEdgeStyle, true)
                .frame(width: row.width, height: 38, alignment: .top)
                .position(x: row.midX, y: 19), width: 428, height: 80)
            defer { window.close() }
            let first: IslandHoverHitTargetID.UpdateAction = stage == .available ? .download : .install
            let second: IslandHoverHitTargetID.UpdateAction = stage == .available ? .skip : .later
            let a = try XCTUnwrap(bridge.targetFrame(.init(update: first), in: window))
            XCTAssertEqual(row, a)
            if stage == .available {
                XCTAssertNil(bridge.targetFrame(.init(update: second), in: window))
                let hidden = geometry.close(in: a)
                XCTAssertFalse(bridge.mouseDown(at: CGPoint(x: hidden.midX, y: hidden.midY),
                    in: window, allowed: false, compact: .update))
                bridge.setUpdateHover(.button(.download))
                settle(window)
                XCTAssertEqual(bridge.targetFrame(.init(update: first), in: window), a)
                bridge.setUpdateHover(.gap)
                settle(window)
            }
            let b = try XCTUnwrap(bridge.targetFrame(.init(update: second), in: window))
            XCTAssertEqual(geometry.close(in: a), b)
            let primary = CGPoint(x: a.midX, y: a.midY)
            let secondary = CGPoint(x: b.midX + (side == .left ? 5 : -5), y: b.midY - 3)
            let gap = CGPoint(x: b.minX + 1, y: b.maxY - 1)
            XCTAssertFalse(bridge.mouseDown(at: gap, in: window, allowed: false, compact: .update))
            XCTAssertFalse(bridge.mouseDown(at: primary, in: window, allowed: false, compact: nil))
            XCTAssertTrue(bridge.mouseDown(at: primary, in: window, allowed: false, compact: .update))
            XCTAssertEqual(bridge.pressedID, .init(update: first))
            bridge.mouseDragged(at: secondary, in: window, allowed: false, compact: .update)
            bridge.mouseUp(at: primary, in: window, allowed: false, compact: .update)
            XCTAssertTrue(bridge.mouseDown(at: secondary, in: window, allowed: false, compact: .update))
            bridge.mouseUp(at: secondary, in: window, allowed: false)
            XCTAssertEqual(calls, [])
            for point in [primary, secondary] {
                XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: false, compact: .update))
                bridge.mouseUp(at: point, in: window, allowed: false, compact: .update)
                bridge.mouseUp(at: point, in: window, allowed: false, compact: .update)
            }
            XCTAssertEqual(calls, [first, second])
            if stage == .available {
                bridge.setUpdateHover(nil)
                settle(window)
                XCTAssertNil(bridge.targetFrame(.init(update: second), in: window))
                XCTAssertEqual(bridge.targetFrame(.init(update: first), in: window), a)
            }
        }
    }

    func testDisabledCompactControlsRejectFirstMouse() {
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(false)
        let row = HStack(spacing: 0) {
            IslandUpdateAvailablePill(displayVersion: "1", geometry: .init(stage: .available, mirrored: false),
                onDownload: { XCTFail() }, onSkip: { XCTFail() }, onInstall: {}, onLater: {},
                restartDeferralReason: nil, hitBridge: bridge)
        }
        let window = panel(row.disabled(true), width: 100, height: 43)
        defer { window.close() }
        for id in [IslandHoverHitTargetID(update: .download), .init(update: .skip)] {
            XCTAssertNil(bridge.targetFrame(id, in: window))
        }
    }

    func testLanguageKeyboardSelectionSearchScrollAndEscape() throws {
        var selected = [String]()
        let window = panel(IslandLanguagePickerPanel(selectedLanguage: AppLanguage.find(code: "es"),
            leadingOption: IslandLanguageControl.offOption(), onSelectLanguage: { selected.append($0?.code ?? "off") }))
        defer { window.close() }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(editor.accessibilityLabel(), "Search languages")
        func type(_ text: String) {
            editor.string = text
            editor.didChangeText()
            settle(window)
        }
        func key(_ command: Selector) {
            editor.doCommand(by: command)
            settle(window)
        }
        let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
        let enter = #selector(NSResponder.insertNewline(_:)), esc = #selector(NSResponder.cancelOperation(_:))
        type("zzzzz")
        key(enter)
        XCTAssertTrue(selected.isEmpty)
        type("e")
        key(up)
        key(enter)
        XCTAssertEqual(selected, ["gl"], "Wrap from the first result to the fifth row")
        key(esc)
        XCTAssertTrue(editor.string.isEmpty)
        key(down)
        key(enter)
        XCTAssertEqual(selected.last, "off")
        type("es")
        key(enter)
        XCTAssertEqual(selected.last, "es")
        XCTAssertTrue(window.firstResponder === editor)
    }

    func testLanguageKeyboardOpensAndLeavesGroupedFlagBeforeChoosingVariant() throws {
        var selected = [String]()
        let window = panel(IslandLanguagePickerPanel(selectedLanguage: nil,
                             onSelectLanguage: { selected.append($0?.code ?? "auto") }))
        defer { window.close() }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let items = IslandLanguageControl.pickerOptions()
        let group = try XCTUnwrap(items.firstIndex { $0.countryCode == "ES" })
        let variants = IslandLanguageControl.variantOptions(for: items[group])
        XCTAssertGreaterThan(variants.count, 1)
        func key(_ command: Selector) {
            editor.doCommand(by: command)
            settle(window)
        }
        for _ in 0...group { key(#selector(NSResponder.moveDown(_:))) }
        key(#selector(NSResponder.insertNewline(_:)))
        key(#selector(NSResponder.cancelOperation(_:)))
        key(#selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(selected.isEmpty)
        key(#selector(NSResponder.moveDown(_:)))
        key(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(selected, [try XCTUnwrap(variants[1].language?.code)])
    }
}
