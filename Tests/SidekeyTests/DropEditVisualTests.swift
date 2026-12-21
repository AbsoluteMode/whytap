import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class DropEditVisualTests: XCTestCase {
    func testEditCoversOnlyTheSelectedLinesWithoutScreenRecording() throws {
        let text = "Пришли макет сегодня."
        let rect = CGRect(x: 25, y: 15, width: 262, height: 28)
        let box = CGRect(x: 0, y: 0, width: 312, height: 58)
        let line = DropEditTarget.Line(rect: rect, local: NSRange(location: 0, length: text.utf16.count))
        let tinted = NSColor(srgbRed: 0.86, green: 0.92, blue: 1, alpha: 1)
        for (name, paper, dark) in [("light", NSColor.white, false), ("dark", NSColor(white: 0.13, alpha: 1), true),
                                    ("tint", tinted, false)] {
            let ink: NSColor = dark ? .white : .black
            let style = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key("AXForegroundColor"): ink.cgColor,
                NSAttributedString.Key("AXBackgroundColor"): name == "tint" ? tinted.cgColor : NSColor.clear.cgColor,
                NSAttributedString.Key("AXFont"): ["AXFontSize": 23]
            ])
            let stencil = try XCTUnwrap(DropEditGlow.typeset(text, lines: [line], box: box, style: style))
            if name == "tint" { XCTAssertEqual(stencil.background, tinted.cgColor) }
            let image = stencil.mask
            XCTAssertEqual(stencil.dark, dark)
            let root = CALayer()
            root.frame = box
            root.sublayers = DropEditGlow.layers(stencil: stencil, box: box, lines: [rect],
                                                   reduced: true, finishing: false)
            func frame(selected: Bool) throws -> CGImage {
                let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.scaleBy(x: 2, y: 2)
                context.setFillColor(paper.cgColor)
                context.fill(box)
                if selected {
                    context.setFillColor(NSColor.systemBlue.cgColor)
                    context.fill(rect)
                }
                root.render(in: context)
                return try XCTUnwrap(context.makeImage())
            }
            let cover = try XCTUnwrap(root.sublayers?.first)
            // These rows have no per-letter positions. Even a known paper
            // color must leave the editor's own words visible until selection.
            XCTAssertTrue(cover.isHidden)
            cover.isHidden = false
            let normal = try frame(selected: false)
            let selected = try frame(selected: true)
            XCTAssertEqual(try XCTUnwrap(normal.dataProvider?.data) as Data, try XCTUnwrap(selected.dataProvider?.data) as Data)
            let shape = try XCTUnwrap(root.sublayers?.first?.mask as? CAShapeLayer)
            XCTAssertFalse(try XCTUnwrap(shape.path).contains(CGPoint(x: 4, y: 20)))
            if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                try save(selected, directory, "cover-" + name)
            }
        }
    }

    func testEstimatedRowsDrawOnlyThinFadingLinesInBothPhases() throws {
        let text = "Пришли макет до обеда."
        let box = CGRect(x: 100, y: 120, width: 196, height: 66)
        let lines = [
            DropEditTarget.Line(rect: CGRect(x: 149, y: 125, width: 135, height: 20),
                                local: NSRange(location: 0, length: 12)),
            DropEditTarget.Line(rect: CGRect(x: 112, y: 152, width: 91, height: 20),
                                local: NSRange(location: 13, length: 9))
        ]
        let style = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key("AXBackgroundColor"): NSColor.white.cgColor,
            NSAttributedString.Key("AXForegroundColor"): NSColor.black.cgColor
        ])
        let stencil = try XCTUnwrap(DropEditGlow.typeset(text, lines: lines, box: box, style: style))
        for finishing in [false, true] {
            let root = CALayer()
            root.frame = CGRect(origin: .zero, size: box.size)
            root.sublayers = DropEditGlow.layers(stencil: stencil, box: box, lines: lines.map(\.rect),
                                                 reduced: true, finishing: finishing)
            let layers = try XCTUnwrap(root.sublayers)
            XCTAssertTrue(layers[0].isHidden)
            let mask = try XCTUnwrap(layers[1].mask)
            XCTAssertNil(mask.contents)
            let strokes = try XCTUnwrap(mask.sublayers as? [CAGradientLayer])
            XCTAssertEqual(strokes.map(\.frame), [
                CGRect(x: 49, y: 39, width: 135, height: 1.5),
                CGRect(x: 12, y: 12, width: 91, height: 1.5)
            ])
            for stroke in strokes {
                let colors = try XCTUnwrap(stroke.colors as? [CGColor])
                XCTAssertEqual(colors.first?.alpha, 0)
                XCTAssertEqual(colors.last?.alpha, 0)
                XCTAssertGreaterThan(colors[1].alpha, 0.75)
            }
            let context = try XCTUnwrap(CGContext(data: nil, width: 392, height: 132, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            root.render(in: context)
            let image = try XCTUnwrap(context.makeImage())
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            let painted = (0..<image.height).filter { row in
                (0..<image.width).contains { x in bytes[row * image.bytesPerRow + x * 4 + 3] > 0 }
            }
            XCTAssertEqual(painted, [51, 52, 53, 105, 106, 107])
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
        XCTAssertEqual(stroke(110).minY, 0)
        XCTAssertLessThan(stroke(118).maxY, 0)
    }

    func testUnderlineKeepsColorWhenTheEditorOmitsBothColors() throws {
        // The app appearance can be the opposite of the field's. The resting
        // stroke must read against either paper, including with Reduce Motion.
        let size = CGSize(width: 300, height: 24)
        let linearRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        for dark in [false, true] {
            let effect = DropEditGlow.effect(size: size, dark: dark, reduced: false,
                                             finishing: false, underlined: true)
            let still = DropEditGlow.effect(size: size, dark: dark, reduced: true,
                                            finishing: false, underlined: true)
            let track = try XCTUnwrap(still.sublayers?.first as? CAGradientLayer)
            let resting = try XCTUnwrap(track.colors as? [CGColor])
            XCTAssertEqual(still.sublayers?.count, 1)
            XCTAssertEqual((effect.sublayers?.first as? CAGradientLayer)?.colors as? [CGColor], resting)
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
            let wave = try XCTUnwrap(effect.sublayers?.last as? CAGradientLayer)
            let colors = try XCTUnwrap(wave.colors as? [CGColor])
            let peak = try XCTUnwrap(NSColor(cgColor: colors[colors.count / 2])?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(peak.greenComponent, 0.8)
            XCTAssertGreaterThan(peak.blueComponent, 0.95)
            XCTAssertNotNil(wave.animation(forKey: "sweep"))
        }
    }

    func testInkInLightAndDarkEditorsAndReducedMotion() throws {
        for dark in [false, true] {
            let frame = CGRect(x: 0, y: 0, width: 470, height: 50)
            let text = "Пришли макет сегодня. Я жду с утра."
            let style = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key("AXForegroundColor"): (dark ? NSColor.white : .black).cgColor,
                NSAttributedString.Key("AXFont"): ["AXFontSize": 23]
            ])
            let line = DropEditTarget.Line(rect: frame, local: NSRange(location: 0, length: text.utf16.count))
            let stencil = try XCTUnwrap(DropEditGlow.typeset(text, lines: [line], box: frame, style: style))
            XCTAssertEqual(stencil.dark, dark)
            let image = stencil.mask
            let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
            let alpha = stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
            XCTAssertTrue(alpha.contains(0))
            XCTAssertTrue(alpha.contains(where: { $0 > 200 }))
            let moving = DropEditGlow.effect(size: frame.size, dark: dark, reduced: false, finishing: false)
            XCTAssertNotNil(moving.sublayers?.last?.animation(forKey: "sweep"))
            let still = DropEditGlow.effect(size: frame.size, dark: dark, reduced: true, finishing: false)
            XCTAssertNil(still.sublayers?.last?.animationKeys())
            if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                let bitmap = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                bitmap.scaleBy(x: 2, y: 2)
                bitmap.setFillColor(stencil.background)
                bitmap.fill(frame)
                bitmap.draw(image, in: frame)
                let mask = CALayer()
                mask.frame = frame
                mask.contents = stencil.mask
                still.mask = mask
                still.render(in: bitmap)
                try save(XCTUnwrap(bitmap.makeImage()), directory, dark ? "dark" : "light")
            }
        }
    }

    func testInkRestsBetweenPassesAndFinishesWithOneReflection() throws {
        for (width, cycle, finish) in [(140, 1.65, 0.47), (470, 2.87, 0.74)] {
            let size = CGSize(width: width, height: 80)
            for finishing in [false, true] {
                let effect = DropEditGlow.effect(size: size, dark: false, reduced: false, finishing: finishing)
                let wave = try XCTUnwrap(effect.sublayers?.last)
                let sweep = try XCTUnwrap(wave.animation(forKey: "sweep") as? CAKeyframeAnimation)
                XCTAssertEqual(sweep.duration, finishing ? finish : cycle, accuracy: 0.001)
                XCTAssertEqual(sweep.repeatCount, finishing ? 0 : .infinity)
                // Both the return to the model layer and the loop seam are outside the letters.
                let path = try XCTUnwrap(sweep.values as? [CGFloat])
                XCTAssertLessThanOrEqual(try XCTUnwrap(path.first) + wave.frame.width / 2, 0.001)
                XCTAssertGreaterThanOrEqual(wave.frame.minX, size.width - 0.001)
                if !finishing {
                    XCTAssertEqual(path.suffix(2), [wave.position.x, wave.position.x])
                }
                let still = DropEditGlow.effect(size: size, dark: false, reduced: true, finishing: finishing)
                XCTAssertTrue(try XCTUnwrap(still.sublayers).allSatisfy { $0.animationKeys() == nil })
            }
            XCTAssertEqual(DropEditGlow.inkFadeDelay(width: size.width, reduced: false) + 0.055,
                           finish, accuracy: 0.001)
        }
    }

    func testReflectionKeepsOpaqueInkAtTheEdgesInBothThemes() throws {
        for dark in [false, true] {
            let effect = DropEditGlow.effect(size: CGSize(width: 470, height: 80), dark: dark,
                                             reduced: false, finishing: false)
            let wave = try XCTUnwrap(effect.sublayers?.last)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            func samples() throws -> [[Int]] {
                let ctx = try XCTUnwrap(CGContext(data: nil, width: 470, height: 80, bitsPerComponent: 8,
                    bytesPerRow: 470 * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                effect.render(in: ctx)
                let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
                return withExtendedLifetime(ctx) {
                    [5, 235, 465].map { x in
                        let offset = (40 * 470 + x) * 4
                        return (0..<4).map { Int(bytes[offset + $0]) }
                    }
                }
            }
            let base = try samples()
            wave.position.x = effect.bounds.midX
            let lit = try samples()
            XCTAssertEqual(base.first, lit.first)
            XCTAssertEqual(base.last, lit.last)
            XCTAssertTrue(lit.allSatisfy { $0[3] == 255 })
            let highlight = dark ? [252, 252, 255] : [19, 111, 172]
            for channel in 0..<3 {
                XCTAssertEqual(lit[1][channel], highlight[channel], accuracy: 5)
            }
            XCTAssertGreaterThan(lit[1][1], base[1][1] + 30)
        }
    }

    func testGlyphPositionsFollowEditorAndPreserveBlankSpace() throws {
        // A wide gap that stretching the full line would fill with ink.
        let box = CGRect(x: 412, y: 233, width: 140, height: 28)
        let line = DropEditTarget.Line(rect: box, local: NSRange(location: 0, length: 3),
                                       origins: [0: 412, 1: 434, 2: 530])
        let style = NSAttributedString(string: "МММ", attributes: [
            NSAttributedString.Key("AXBackgroundColor"): NSColor.white.cgColor
        ])
        let stencil = try XCTUnwrap(DropEditGlow.typeset("МММ", lines: [line], box: box, style: style))
        let layers = DropEditGlow.layers(stencil: stencil, box: box, lines: [box], reduced: true, finishing: false)
        XCTAssertFalse(layers[0].isHidden)
        XCTAssertNotNil(layers[1].mask?.contents)
        let mask = stencil.mask
        let bytes = try XCTUnwrap(mask.dataProvider?.data) as Data
        func hasInk(_ range: Range<Int>) -> Bool {
            (0..<mask.height).contains { row in
                range.contains { x in bytes[row * mask.bytesPerRow + x * 4 + 3] > 100 }
            }
        }
        XCTAssertTrue(hasInk(0..<44))
        XCTAssertTrue(hasInk(44..<88))
        XCTAssertFalse(hasInk(92..<230))
        XCTAssertTrue(hasInk(236..<280))
    }

    func testHintAndRecordingAtActualWingWidths() throws {
        let modifier = HotkeyShortcut.modifier(.rightCommand)
        let hint = HotkeyHintView(contents: modifier.contents, style: .graphite)
        XCTAssertFalse(hint.showsContainer)
        XCTAssertEqual(hint.capChrome, .graphite)
        XCTAssertEqual(hint.combinedAccessibilityLabel, "Right Command key")
        let cases: [(String, IslandAgentFlowStore.Wing, CGFloat)] = [
            ("hint", .editHint(modifier), 92),
            ("option", .editHint(.modifier(.rightOption)), 92),
            ("combo", .editHint(.combo(.optionQ)), 96),
            ("unchanged", .editHint(.modifier(.rightCommand), unchanged: true), 146),
            ("voice", .editVoice("Сделай мягче"), DropEditVoice.width(for: "Сделай мягче")),
            ("long", .editVoice(String(repeating: "Сделай мягче ", count: 6)), 260)
        ]
        for (name, wing, width) in cases {
            let render = ImageRenderer(content: IslandAgentWingView(wing: wing, faceWidth: width,
                activityLabel: "", height: 36, onComposingFocusChange: { _ in })
                .frame(width: width, height: 36).background(Color.black))
            render.scale = 3
            let image = try XCTUnwrap(render.cgImage)
            XCTAssertEqual(image.width, Int(width * 3))
            if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                try save(image, directory, name)
            }
        }
    }

    private func save(_ image: CGImage, _ directory: String, _ name: String) throws {
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}
