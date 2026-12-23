import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class EdgeEditTests: XCTestCase {
    let sides: [IslandPosition] = [.left, .right, .top, .bottom]
    let backtick = EdgeEditHint(shortcut: .combo(.init(keyCode: UInt32(kVK_ANSI_Grave),
                                                      modifiers: 0, keyTitle: "`")), gesture: .tap)
    let hold = EdgeEditHint(shortcut: .holdSpace, gesture: .hold)
    let long = EdgeEditHint(shortcut: .combo(.init(keyCode: UInt32(kVK_ForwardDelete),
        modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey), keyTitle: "Forward Delete")), gesture: .hold)

    func testOnlyTheRestingLightOffersEdit() {
        let model = EdgeFanModel()
        XCTAssertNil(model.editLegend)
        let idle = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, editHint: backtick)
        model.status = idle
        XCTAssertEqual(model.editLegend?.hint, backtick)
        model.hovered = .orb
        model.expanded = true
        XCTAssertNil(model.editLegend)
        model.expanded = false
        model.status = EdgeFanStatus(permitsHover: false, recording: false, dimmed: false, editHint: backtick)
        XCTAssertEqual(model.editLegend?.hint, backtick)
        model.status.editHint = hold
        XCTAssertEqual(model.editLegend?.hint, hold)
        model.status.editHint = nil
        XCTAssertNil(model.editLegend)
        model.status = EdgeFanStatus(permitsHover: true, recording: true, dimmed: false, editHint: backtick)
        XCTAssertNil(model.editLegend)
        let otherTasks: [(inout EdgeFanStatus) -> Void] = [
            { $0.voice = .dropVoice }, { $0.voice = .dropProcessing },
            { $0.command = .calendar }, { $0.drawerOpen = true }, { $0.closesAnswer = true },
            { $0.hasRequest = true }
        ]
        for change in otherTasks {
            model.status = idle
            change(&model.status)
            XCTAssertNil(model.editLegend)
        }
    }

    func testLegendKeepsCornersClearAndLeavesClicksToTheEditor() {
        let area = CGRect(x: -1280, y: -70, width: 1024, height: 600)
        for side in sides {
            for fraction: CGFloat in [0, 0.12, 0.5, 0.88, 1] {
                let edge = EdgeAnchor(side: side, fraction: fraction)
                let layout = EdgeFanLayout(anchor: edge, slots: [.clipboard, .calendar], in: area)
                let panel = edge.fanFrame(in: area, size: layout.size)
                let light = layout.rect(.orb, open: false)
                XCTAssertEqual(layout.target(at: CGPoint(x: light.midX, y: light.midY), open: false), .orb)
                for hint in [backtick, hold, long] {
                    let rect = layout.editFrame(for: hint.size)
                    XCTAssertTrue(CGRect(origin: .zero, size: layout.size).contains(rect))
                    XCTAssertFalse(light.intersects(rect))
                    for x in [rect.minX, rect.midX, rect.maxX] {
                        for y in [rect.minY, rect.midY, rect.maxY] {
                            XCTAssertNil(layout.target(at: CGPoint(x: x, y: y), open: false))
                        }
                    }
                    let screen = rect.offsetBy(dx: panel.minX, dy: panel.minY)
                    var popups = EdgePopupLayout(anchor: edge, occupied: [screen])
                    for kind in [EdgePopupLayout.Kind.notification, .status] {
                        let frame = popups.place(CGSize(width: 248, height: 34), in: area, kind: kind)
                        XCTAssertTrue(area.contains(frame))
                        XCTAssertFalse(frame.intersects(screen))
                        popups.occupied.append(frame)
                    }
                }
            }
        }
    }

    func testKeycapsFitAndUseTheCurrentGesture() throws {
        for hint in [backtick, hold, long, EdgeEditHint(shortcut: .modifier(.rightOption), gesture: .hold),
                     EdgeEditHint(shortcut: .combo(.optionQ), gesture: .tap)] {
            let hotkey = hint.hotkey
            XCTAssertEqual(hotkey.label, hint.gesture == .hold ? "Hold" : nil)
            XCTAssertEqual(hotkey.contents, hint.shortcut.contents)
            let key = try XCTUnwrap(ImageRenderer(content: hotkey.fixedSize()).cgImage)
            XCTAssertEqual(CGFloat(key.width), hotkey.graphiteRowWidth, accuracy: 1)
            XCTAssertLessThan(key.height, Int(hint.size.height))
        }
        XCTAssertLessThanOrEqual(backtick.size.width, 72)
        XCTAssertLessThan(hold.size.width, long.size.width)
    }

    func testRenderedHintKeepsTheLightAndNoSecondOrb() throws {
        let area = CGRect(x: 0, y: 0, width: 260, height: 132)
        let state = AppState()
        let flow = IslandAgentFlowStore(responseStore: AskResponseStore(),
                                        dropProviderBrand: { nil }, agentProviderBrand: { nil })
        for side in sides {
            for (name, hint, fraction) in [("key", backtick, 0.5), ("space", hold, 0.0), ("long", long, 1.0)] {
                let model = EdgeFanModel()
                model.layout = EdgeFanLayout(anchor: EdgeAnchor(side: side, fraction: fraction), slots: [], in: area)
                model.status = EdgeFanStatus(permitsHover: true, recording: false, dimmed: false, editHint: hint)
                let desktop = Color(red: 0.16, green: 0.27, blue: 0.41)
                let view = EdgeFanView(model: model, flow: flow, meeting: state).background(desktop)
                let file = "edit-\(side.rawValue)-\(name).png"
                let image = try FeaturesFixture.render(view, size: area.size, dark: true,
                    to: FeaturesFixture.renderDirectory?.appendingPathComponent(file), settle: 0.08)
                let light = model.layout.rect(.orb, open: false)
                let legend = try XCTUnwrap(model.editLegend).frame
                let scale = CGFloat(image.pixelsWide) / area.width
                func pixel(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
                    try XCTUnwrap(image.colorAt(x: Int(x * scale), y: Int((area.maxY - y) * scale))?
                        .usingColorSpace(.sRGB), file)
                }
                XCTAssertGreaterThan(try pixel(light.midX, light.midY).redComponent, 0.85, file)
                let title = legend.maxX - EdgeEditHint.trailing - 21
                var bright = 0
                for x in 0..<21 {
                    for dy in -6...6 where try pixel(title + CGFloat(x), legend.midY + CGFloat(dy)).redComponent > 0.7 {
                        bright += 1
                    }
                }
                XCTAssertGreaterThan(bright, 12, file)
                XCTAssertEqual(try pixel(area.midX, area.midY).blueComponent, 0.41, accuracy: 0.03, file)
            }
        }
    }
}
