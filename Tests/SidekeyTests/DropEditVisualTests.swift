import AppKit
import Carbon.HIToolbox
import SwiftUI
import CoreText
import XCTest
@testable import Sidekey

@MainActor
final class DropEditVisualTests: XCTestCase {
    private func bitmap(_ size: CGSize, scale: CGFloat) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width * scale),
            height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        return context
    }

    func testOnlyUnderlinesArePaintedOnStandardAndRetinaDisplays() throws {
        let box = CGRect(x: 100, y: 120, width: 196, height: 66)
        let lines = [CGRect(x: 149, y: 125, width: 135, height: 20),
                     CGRect(x: 112, y: 152, width: 91, height: 20)]
        for scale: CGFloat in [1, 2] {
            for finishing in [false, true] {
                let layer = DropEditGlow.underlineLayer(box: box, lines: lines, reduced: true,
                                                        finishing: finishing, scale: scale)
                XCTAssertNil(layer.contents)
                let mask = try XCTUnwrap(layer.mask)
                XCTAssertNil(mask.contents)
                let strokes = try XCTUnwrap(mask.sublayers as? [CAGradientLayer])
                let thickness: CGFloat = scale == 1 ? 2 : 1.5
                XCTAssertEqual(strokes.map(\.frame), [
                    CGRect(x: 49, y: 39, width: 135, height: thickness),
                    CGRect(x: 12, y: 12, width: 91, height: thickness)
                ])
                for stroke in strokes {
                    XCTAssertNil(stroke.contents)
                    XCTAssertEqual(stroke.contentsScale, scale)
                    let colors = try XCTUnwrap(stroke.colors as? [CGColor])
                    XCTAssertEqual(colors.map(\.alpha), [0, 1, 1, 0])
                }
                let context = try bitmap(box.size, scale: scale)
                layer.render(in: context)
                let image = try XCTUnwrap(context.makeImage())
                let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
                let painted = (0..<image.height).filter { row in
                    (0..<image.width).contains { x in bytes[row * image.bytesPerRow + x * 4 + 3] > 0 }
                }
                XCTAssertEqual(painted, scale == 1 ? [25, 26, 52, 53] : [51, 52, 53, 105, 106, 107])
            }
        }
    }

    func testUnderlineLeavesHostTextAndNativeSelectionIntact() throws {
        let box = CGRect(x: 0, y: 0, width: 312, height: 58)
        for dark in [false, true] {
            for selected in [false, true] {
                // Only this synthetic editor draws text. The overlay gets rectangles alone.
                let context = try bitmap(box.size, scale: 2)
                let paper = dark ? NSColor(white: 0.13, alpha: 1) : .white
                context.setFillColor(paper.cgColor)
                context.fill(box)
                let text = NSAttributedString(string: "Пришли макет до обеда.", attributes: [
                    .foregroundColor: dark || selected ? NSColor.white : NSColor.black,
                    .font: NSFont.systemFont(ofSize: 21)
                ])
                let line = CTLineCreateWithAttributedString(text)
                let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                let row = CGRect(x: 24, y: 14, width: width, height: 28)
                if selected {
                    context.setFillColor(NSColor.systemBlue.cgColor)
                    context.fill(CGRect(x: row.minX, y: box.maxY - row.maxY, width: width, height: row.height))
                }
                context.textPosition = CGPoint(x: row.minX, y: box.maxY - row.maxY + 6)
                CTLineDraw(line, context)
                let before = try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data
                let layer = DropEditGlow.underlineLayer(box: box, lines: [row], reduced: false, finishing: selected)
                layer.render(in: context)
                let image = try XCTUnwrap(context.makeImage())
                let after = try XCTUnwrap(image.dataProvider?.data) as Data
                let textEnd = Int(row.maxY * 2) * image.bytesPerRow
                XCTAssertTrue(before.prefix(textEnd).elementsEqual(after.prefix(textEnd)))
                XCTAssertFalse(before == after)
                if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                    try save(image, directory, (dark ? "dark" : "light") + (selected ? "-selected" : ""))
                }
            }
        }
    }

    func testUnderlineFitsTightRowsAndDoesNotStickToTheViewport() {
        let box = CGRect(x: 20, y: 50, width: 200, height: 60)
        func stroke(_ bottom: CGFloat, next: CGFloat? = nil, scale: CGFloat = 2) -> CGRect {
            let row = CGRect(x: 25, y: bottom - 18, width: 92, height: 18)
            return DropEditGlow.underline(for: row, in: box, nextTop: next, scale: scale).frame
        }
        XCTAssertEqual(stroke(80, scale: 1), CGRect(x: 5, y: 28, width: 92, height: 2))
        XCTAssertEqual(stroke(80, next: 80), CGRect(x: 5, y: 30, width: 92, height: 1))
        XCTAssertEqual(stroke(80, next: 81).minY, 29)
        // The last physical pixel of the descender in “Жду.” ends at 109.
        XCTAssertEqual(stroke(109.5), CGRect(x: 5, y: 0, width: 92, height: 1))
        XCTAssertEqual(stroke(110).minY, 0)
        XCTAssertLessThan(stroke(118).maxY, 0)
    }

    func testRestingColorSurvivesBothPapersAndReduceMotion() throws {
        let size = CGSize(width: 300, height: 24)
        let still = DropEditGlow.effect(size: size, reduced: true, finishing: false)
        let track = try XCTUnwrap(still.sublayers?.first as? CAGradientLayer)
        let resting = try XCTUnwrap(track.colors as? [CGColor])
        XCTAssertEqual(still.sublayers?.count, 1)
        let hues = try resting.map { try XCTUnwrap(NSColor(cgColor: $0)?.usingColorSpace(.sRGB)).hueComponent }
        XCTAssertGreaterThanOrEqual(hues.count, 5)
        XCTAssertGreaterThan(try XCTUnwrap(hues.first), 0.88) // berry
        XCTAssertLessThan(try XCTUnwrap(hues.last), 0.5) // teal
        XCTAssertEqual(hues, hues.sorted(by: >))
        for finishing in [false, true] {
            for reduced in [false, true] {
                let effect = DropEditGlow.effect(size: size, reduced: reduced, finishing: finishing)
                let base = try XCTUnwrap(effect.sublayers?.first as? CAGradientLayer)
                XCTAssertEqual(base.colors as? [CGColor], resting)
                XCTAssertEqual(effect.sublayers?.count, reduced ? 1 : 2)
                XCTAssertNil(base.animationKeys())
            }
        }
        let linearRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        for color in resting {
            let c = try XCTUnwrap(NSColor(cgColor: color)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(c.saturationComponent, 0.5)
            let linear = try XCTUnwrap(color.converted(to: linearRGB, intent: .relativeColorimetric,
                                                       options: nil)?.components)
            let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
            XCTAssertGreaterThan(1.05 / (luminance + 0.05), 3)
            // Relative luminance of the dark test editor (#212226) is 0.016.
            XCTAssertGreaterThan((luminance + 0.05) / (0.016 + 0.05), 3)
        }
    }

    func testUnderlineRestsBetweenPassesAndFinishesWithOneReflection() throws {
        for (width, cycle, finish) in [(140, 1.65, 0.47), (470, 2.87, 0.74)] {
            let size = CGSize(width: width, height: 80)
            for finishing in [false, true] {
                let effect = DropEditGlow.effect(size: size, reduced: false, finishing: finishing)
                let wave = try XCTUnwrap(effect.sublayers?.last)
                let sweep = try XCTUnwrap(wave.animation(forKey: "sweep") as? CAKeyframeAnimation)
                XCTAssertEqual(sweep.duration, finishing ? finish : cycle, accuracy: 0.001)
                XCTAssertEqual(sweep.repeatCount, finishing ? 0 : .infinity)
                // Both the return to the model layer and the loop seam are outside the stroke.
                let path = try XCTUnwrap(sweep.values as? [CGFloat])
                XCTAssertLessThanOrEqual(try XCTUnwrap(path.first) + wave.frame.width / 2, 0.001)
                XCTAssertGreaterThanOrEqual(wave.frame.minX, size.width - 0.001)
                if finishing {
                    XCTAssertEqual(path.count, 2)
                } else {
                    XCTAssertEqual(path.suffix(2), [wave.position.x, wave.position.x])
                    let rest = try XCTUnwrap(sweep.keyTimes?.dropFirst().first)
                    XCTAssertEqual((1 - rest.doubleValue) * sweep.duration, 0.33, accuracy: 0.001)
                }
            }
            XCTAssertEqual(DropEditGlow.inkFadeDelay(width: size.width, reduced: false) + 0.055,
                           finish, accuracy: 0.001)
            XCTAssertEqual(DropEditGlow.inkFadeDelay(width: size.width, reduced: true), 0.41, accuracy: 0.001)
        }
    }

    func testMovingReflectionKeepsTheStrokeAndTaperedEdges() throws {
        let box = CGRect(x: 0, y: 0, width: 470, height: 80)
        let row = CGRect(x: 0, y: 20, width: 470, height: 20)
        let layer = DropEditGlow.underlineLayer(box: box, lines: [row], reduced: false, finishing: false, scale: 1)
        let wave = try XCTUnwrap(layer.sublayers?.last)
        func samples() throws -> [[Int]] {
            let context = try bitmap(box.size, scale: 1)
            layer.render(in: context)
            let image = try XCTUnwrap(context.makeImage())
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            return [0, 18, 235, 452, 469].map { x in
                let offset = 41 * image.bytesPerRow + x * 4
                return (0..<4).map { Int(bytes[offset + $0]) }
            }
        }
        let base = try samples()
        wave.position.x = layer.bounds.midX
        let lit = try samples()
        XCTAssertEqual(base.prefix(2), lit.prefix(2))
        XCTAssertEqual(base.suffix(2), lit.suffix(2))
        XCTAssertLessThan(lit[0][3], 50)
        XCTAssertLessThan(lit[4][3], 50)
        XCTAssertTrue(lit[1...3].allSatisfy { $0[3] == 255 })
        for (channel, expected) in [128, 229, 255].enumerated() {
            XCTAssertEqual(lit[2][channel], expected, accuracy: 5)
        }
        XCTAssertGreaterThan(lit[2][1], base[2][1] + 30)
    }

    func testDropEditHintAtActualWingWidths() throws {
        let backtick = HotkeyShortcut.combo(.init(keyCode: UInt32(kVK_ANSI_Grave), modifiers: 0, keyTitle: "`"))
        let long = HotkeyTapCombo(keyCode: UInt32(kVK_ForwardDelete),
                                  modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey),
                                  keyTitle: "Forward Delete")
        let cases: [(String, HotkeyShortcut, HotkeyGesture, String)] = [
            ("backtick", backtick, .tap, "Backtick key"),
            ("space", .holdSpace, .hold, "Hold, Space bar"),
            ("option", .modifier(.rightOption), .hold, "Hold, Right Option key"),
            ("combo", .combo(.optionQ), .hold, "Hold, Option key, Q key"),
            ("toggle", .combo(.optionSpace), .tap, "Option key, Space bar"),
            ("long", .combo(long), .hold, "Hold, Control key, Option key, Shift key, Command key, Forward Delete key")
        ]
        for (name, shortcut, gesture, spoken) in cases {
            let hint = DropEditHint(shortcut: shortcut, gesture: gesture)
            XCTAssertFalse(hint.hotkey.showsContainer)
            XCTAssertEqual(hint.hotkey.capChrome, .graphite)
            XCTAssertEqual(hint.hotkey.contents, shortcut.contents)
            XCTAssertEqual(hint.hotkey.combinedAccessibilityLabel, spoken)
            let width = hint.width
            let intrinsic = try XCTUnwrap(ImageRenderer(content: hint).cgImage)
            XCTAssertLessThanOrEqual(CGFloat(intrinsic.width), width, name)
            XCTAssertLessThanOrEqual(intrinsic.height, 36, name)
            for scale: CGFloat in [1, 2] {
                let render = ImageRenderer(content: hint.frame(width: width, height: 36).background(Color.black))
                render.scale = scale
                let image = try XCTUnwrap(render.cgImage)
                XCTAssertEqual(image.width, Int(width * scale), name)
                XCTAssertEqual(image.height, Int(36 * scale), name)
                if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                    try save(image, directory, "hint-" + name + (scale == 1 ? "" : "@2x"))
                }
            }
        }
    }

    func testBacktickIsVisibleInsideTheMatteKeycapAtBothDisplayScales() throws {
        let shortcut = HotkeyShortcut.combo(.init(keyCode: UInt32(kVK_ANSI_Grave), modifiers: 0, keyTitle: "`"))
        let hotkey = DropEditHint(shortcut: shortcut, gesture: .tap).hotkey
        for scale: CGFloat in [1, 2] {
            let render = ImageRenderer(content: hotkey.environment(\.colorScheme, .dark).background(Color.black))
            render.scale = scale
            let image = try XCTUnwrap(render.cgImage)
            let size = CGSize(width: image.width, height: image.height)
            let context = try bitmap(size, scale: 1)
            context.draw(image, in: CGRect(origin: .zero, size: size))
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let inset = Int(5 * scale)
            var bright = 0
            for y in inset..<(image.height - inset) {
                for x in inset..<(image.width - inset) {
                    if pixels[y * context.bytesPerRow + x * 4] > 145 { bright += 1 }
                }
            }
            XCTAssertGreaterThanOrEqual(bright, Int(8 * scale * scale))
        }
    }

    private func save(_ image: CGImage, _ directory: String, _ name: String) throws {
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}
