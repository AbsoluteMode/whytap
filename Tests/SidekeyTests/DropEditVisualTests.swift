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
        for dark in [false, true] {
            let paper: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : .white
            let ink: NSColor = dark ? .white : .black
            let image = try XCTUnwrap(DropEditGlow.typeset(text, lines: [line], box: box, attributes: [
                NSAttributedString.Key("AXForegroundColor"): ink.cgColor,
                NSAttributedString.Key("AXBackgroundColor"): NSColor.clear.cgColor,
                NSAttributedString.Key("AXFont"): ["AXFontSize": 23]
            ]))
            let stencil = try XCTUnwrap(DropEditStencil.make(image: image, frame: box, lines: [rect]))
            XCTAssertEqual(stencil.dark, dark)
            let root = CALayer()
            root.frame = box
            root.sublayers = DropEditGlow.layers(image: image, stencil: stencil, box: box, lines: [rect],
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
            let normal = try frame(selected: false)
            let selected = try frame(selected: true)
            XCTAssertEqual(try XCTUnwrap(normal.dataProvider?.data) as Data, try XCTUnwrap(selected.dataProvider?.data) as Data)
            let shape = try XCTUnwrap(root.sublayers?.first?.mask as? CAShapeLayer)
            XCTAssertFalse(try XCTUnwrap(shape.path).contains(CGPoint(x: 4, y: 20)))
            if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                try save(selected, directory, dark ? "cover-dark" : "cover-light")
            }
        }
    }

    func testInkInLightAndDarkEditorsAndReducedMotion() throws {
        for dark in [false, true] {
            let frame = CGRect(x: 0, y: 0, width: 470, height: 50)
            let editor = Text("Пришли макет сегодня. Я жду с утра.")
                .font(.system(size: 23)).foregroundStyle(dark ? .white : .black)
                .frame(width: frame.width, height: frame.height)
                .background(dark ? Color(white: 0.13) : .white)
            let render = ImageRenderer(content: editor)
            render.scale = 2
            let image = try XCTUnwrap(render.cgImage)
            let stencil = try XCTUnwrap(DropEditStencil.make(image: image, frame: frame, lines: [frame]))
            XCTAssertEqual(stencil.dark, dark)
            XCTAssertEqual(stencil.mask.width, image.width)
            let data = try XCTUnwrap(stencil.mask.dataProvider?.data)
            let bytes = data as Data
            XCTAssertTrue(bytes.contains(0))
            XCTAssertTrue(bytes.contains(where: { $0 > 200 }))
            let moving = DropEditGlow.effect(size: frame.size, dark: dark, reduced: false, finishing: false)
            XCTAssertNotNil(moving.sublayers?.last?.animation(forKey: "sweep"))
            let still = DropEditGlow.effect(size: frame.size, dark: dark, reduced: true, finishing: false)
            XCTAssertNil(still.sublayers?.last?.animationKeys())
            if let directory = ProcessInfo.processInfo.environment["WHYTAP_EDIT_RENDER"] {
                let bitmap = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                bitmap.scaleBy(x: 2, y: 2)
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

    func testHintAndRecordingAtActualWingWidths() throws {
        let cases: [(String, IslandAgentFlowStore.Wing, CGFloat)] = [
            ("hint", .editHint(.modifier(.rightCommand)), 92),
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
