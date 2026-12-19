import AppKit
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class DropEditVisualTests: XCTestCase {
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
